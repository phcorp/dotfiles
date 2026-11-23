"""Claude plugin reconciliation uses fake claude/npm commands and never touches real plugins."""
import json
import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

FAKE_CLAUDE = r'''#!/bin/sh
printf '%s\n' "$*" >> "$FAKE/log"
case "$*" in
    'plugin list --json') cat "$FAKE/plugins.json" ;;
    'plugin marketplace list --json') cat "$FAKE/markets.json" ;;
esac
'''

FAKE_NPM = r'''#!/bin/sh
printf 'npm %s\n' "$*" >> "$FAKE/log"
case "$1" in
    ls) for pkg; do :; done; grep -Fxq "$pkg" "$FAKE/npm-global" ;;
    install) for pkg; do case $pkg in -*|install) ;; *)
        printf '%s\n' "$pkg" >> "$FAKE/npm-global"
        cmd=$pkg; [ "$pkg" != typescript ] || cmd=tsc
        printf '#!/bin/sh\necho "Version 7.0.2"\n' > "$FAKE_BIN/$cmd"; chmod 755 "$FAKE_BIN/$cmd" ;; esac; done ;;
esac
'''


class ClaudePlugins(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='dotfiles-claude-test-')
        self.addCleanup(self.tmp.cleanup)
        self.home = pathlib.Path(self.tmp.name) / 'home'
        self.home.mkdir()
        self.fake = pathlib.Path(self.tmp.name) / 'fake'
        self.fake.mkdir()
        self.bin = pathlib.Path(self.tmp.name) / 'bin'
        self.bin.mkdir()
        (self.fake / 'log').write_text('')
        (self.fake / 'npm-global').write_text('typescript\n')
        self.env = dict(os.environ, HOME=str(self.home), PATH=str(self.bin) + ':/usr/bin:/bin',
                        FAKE=str(self.fake), FAKE_BIN=str(self.bin),
                        XDG_CONFIG_HOME=str(self.home / '.config'),
                        XDG_STATE_HOME=str(self.home / '.local/state'),
                        DOTFILES_SOURCE=str(ROOT),
                        DOTFILES_CONFIG=str(self.home / '.config/dotfiles'),
                        DOTFILES_STATE=str(self.home / '.local/state/dotfiles'),
                        DOTFILES_MODE='non-interactive', DOTFILES_TESTING='1')
        self.stub('claude', FAKE_CLAUDE)
        self.stub('npm', FAKE_NPM)
        self.stub('intelephense', '#!/bin/sh\n')
        self.stub('tsc', '#!/bin/sh\necho "Version 7.0.2"\n')
        self.state(plugins=[
            {'id': 'php-lsp@claude-plugins-official', 'scope': 'user', 'enabled': True},
            {'id': 'playwright@claude-plugins-official', 'scope': 'user', 'enabled': False},
            {'id': 'other@claude-plugins-official', 'scope': 'user', 'enabled': True},
            {'id': 'cloudflare@cloudflare', 'scope': 'project', 'enabled': True},
        ], markets=['claude-plugins-official', 'cloudflare'])

    def stub(self, name, body):
        path = self.bin / name
        path.write_text(body)
        path.chmod(0o755)

    def state(self, plugins, markets):
        (self.fake / 'plugins.json').write_text(json.dumps(plugins))
        (self.fake / 'markets.json').write_text(json.dumps([{'name': m} for m in markets]))

    def run_cli(self, *args):
        return subprocess.run([str(ROOT / 'bin/dotfiles'), *args], env=self.env, cwd=self.home,
                              text=True, capture_output=True, timeout=60)

    def log(self):
        return (self.fake / 'log').read_text().splitlines()

    def mutations(self):
        return [line for line in self.log() if not line.endswith('--json') and not line.startswith('npm ls ')]

    def test_install_reconciles_declared_plugins_only(self):
        result = self.run_cli('plugins', 'install')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.mutations()
        self.assertIn('plugin enable playwright@claude-plugins-official', calls)
        local = f'plugin marketplace add {ROOT}/lib/claude-marketplace'
        self.assertLess(calls.index(local), calls.index('plugin install typescript-native-lsp@dotfiles --scope user'))
        # The retired official TypeScript plugin is never installed.
        self.assertFalse(any('typescript-lsp@' in c for c in calls), calls)
        # A project-scope install does not satisfy the user-scope declaration.
        self.assertIn('plugin install cloudflare@cloudflare --scope user', calls)
        self.assertTrue(all('php-lsp' not in c and 'other@' not in c for c in calls), calls)
        self.assertTrue(all('disable' not in c and 'uninstall' not in c for c in calls), calls)
        market = calls.index('plugin marketplace add typesafe-ai/skills')
        self.assertLess(market, calls.index('plugin install typesafe@typesafe-ai --scope user'))
        market = calls.index('plugin marketplace add janalis/custos')
        self.assertLess(market, calls.index('plugin install custos@custos --scope user'))
        self.assertNotIn('plugin marketplace add cloudflare/skills', calls)
        self.assertFalse(any(c.startswith('npm ') for c in calls), calls)

    def test_install_records_only_packages_it_added(self):
        (self.bin / 'tsc').unlink()
        (self.fake / 'npm-global').write_text('')
        result = self.run_cli('plugins', 'install')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        ledger = (self.home / '.local/state/dotfiles/claude-npm').read_text()
        self.assertEqual(ledger, 'typescript\tcreated-by-dotfiles\n')
        self.assertIn('npm install -g typescript', self.mutations())
        self.assertFalse((self.home / '.local/state/dotfiles/claude-plugins.lock').exists())

    def test_dry_run_only_reads_state(self):
        result = self.run_cli('plugins', 'install', '--dry-run')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.mutations(), [])
        self.assertIn('PLAN enable Claude plugin playwright@claude-plugins-official.', result.stdout)
        self.assertIn('UNCHANGED Claude plugin php-lsp@claude-plugins-official: installed and enabled.', result.stdout)
        self.assertIn('PLAN add Claude marketplace typesafe-ai from GitHub typesafe-ai/skills.', result.stdout)
        self.assertIn('PLAN add Claude marketplace custos from GitHub janalis/custos.', result.stdout)
        self.assertIn('PLAN install Claude plugin custos@custos (user scope).', result.stdout)
        self.assertIn(f'PLAN add Claude marketplace dotfiles from {ROOT}/lib/claude-marketplace.', result.stdout)
        self.assertIn('PLAN install Claude plugin typescript-native-lsp@dotfiles (user scope).', result.stdout)
        self.assertIn('UNCHANGED language server tsc: already available', result.stdout)
        self.assertIn('UNCHANGED Claude plugin typescript-lsp@claude-plugins-official: retired and not active.', result.stdout)
        self.assertFalse((self.home / '.local/state/dotfiles/claude-npm').exists())

    def test_missing_npm_blocks_language_server_but_installs_plugins(self):
        (self.bin / 'npm').unlink()
        (self.bin / 'tsc').unlink()
        result = self.run_cli('plugins', 'install')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('npm is not installed', result.stderr)
        self.assertIn('plugin install typescript-native-lsp@dotfiles --scope user', self.mutations())

    def test_retired_plugin_is_disabled_not_removed(self):
        self.state(plugins=[
            {'id': 'typescript-lsp@claude-plugins-official', 'scope': 'user', 'enabled': True},
        ], markets=['claude-plugins-official'])
        preview = self.run_cli('plugins', 'install', '--dry-run')
        self.assertIn('PLAN disable Claude plugin typescript-lsp@claude-plugins-official', preview.stdout)
        result = self.run_cli('plugins', 'install')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.mutations()
        self.assertIn('plugin disable typescript-lsp@claude-plugins-official', calls)
        self.assertFalse(any('uninstall' in c or 'plugin install typescript-lsp' in c for c in calls), calls)

    def test_outdated_language_server_is_blocked_not_upgraded(self):
        self.stub('tsc', '#!/bin/sh\necho "Version 5.9.3"\n')
        preview = self.run_cli('plugins', 'install', '--dry-run')
        self.assertNotEqual(preview.returncode, 0)
        self.assertIn('BLOCKED language server tsc: found major version 5, need 7 or later', preview.stdout)
        result = self.run_cli('plugins', 'install')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Cannot use tsc: found major version 5', result.stderr)
        self.assertFalse(any(c.startswith('npm ') for c in self.mutations()), self.mutations())
        # Other declared plugins are still reconciled.
        self.assertIn('plugin install typescript-native-lsp@dotfiles --scope user', self.mutations())

    def test_missing_claude_fails_without_changes(self):
        (self.bin / 'claude').unlink()
        result = self.run_cli('plugins', 'install')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Claude Code CLI (claude) is not installed', result.stderr)
        self.assertEqual(self.log(), [])

    def test_update_touches_installed_declared_plugins_and_owned_npm(self):
        state = self.home / '.local/state/dotfiles'
        state.mkdir(parents=True)
        (state / 'claude-npm').write_text('typescript\tcreated-by-dotfiles\n')
        self.state(plugins=[
            {'id': 'php-lsp@claude-plugins-official', 'scope': 'user', 'enabled': True},
            {'id': 'typescript-lsp@claude-plugins-official', 'scope': 'user', 'enabled': False},
            {'id': 'other@claude-plugins-official', 'scope': 'user', 'enabled': True},
        ], markets=['claude-plugins-official'])
        result = self.run_cli('plugins', 'update')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.mutations()
        self.assertEqual(calls[0], 'plugin marketplace update')
        self.assertIn('plugin update php-lsp@claude-plugins-official --scope user', calls)
        self.assertNotIn('plugin update other@claude-plugins-official --scope user', calls)
        self.assertNotIn('plugin update typesafe@typesafe-ai --scope user', calls)
        self.assertNotIn('plugin update typescript-lsp@claude-plugins-official --scope user', calls)
        self.assertEqual(calls[-1], 'npm update -g typescript')

    def test_declaration_validation(self):
        on, off = ('enabled', '-'), ('disabled', '-')
        cases = [
            (('a@b', 'o/r', '-', '-', *on), True),
            (('a@b', 'o/r', 'cmd', 'pkg @scope/pkg', *on), True),
            (('a@b', './lib/market', '-', '-', *on), True),
            (('a@b', 'o/r', 'cmd', 'pkg', 'enabled', '7'), True),
            (('a@b', 'o/r', '-', '-', *off), True),
            (('a', 'o/r', '-', '-', *on), False),
            (('a@b@c', 'o/r', '-', '-', *on), False),
            (('a@b', 'o/r/x', '-', '-', *on), False),
            (('a@b', 'o/r', 'cmd;rm', 'pkg', *on), False),
            (('a@b', 'o/r', 'cmd', 'pkg;x', *on), False),
            (('a@b', 'o/r', 'cmd', '-', *on), False),
            (('a@b', 'o/r', '-', 'pkg', *on), False),
            (('a@b', './', '-', '-', *on), False),
            (('a@b', './lib/../x', '-', '-', *on), False),
            (('a@b', './..', '-', '-', *on), False),
            (('a@b', './lib/', '-', '-', *on), False),
            (('a@b', './l b', '-', '-', *on), False),
            (('a@b', 'o/r', '-', '-', 'maybe', '-'), False),
            (('a@b', 'o/r', 'cmd', 'pkg', *off), False),
            (('a@b', 'o/r', 'cmd', 'pkg', 'enabled', '7a'), False),
            (('a@b', 'o/r', '-', '-', 'enabled', '7'), False),
            (('a@b', 'o/r', '-', '-'), False),
            (('a@b', 'o/r', '-', '-', *on, 'extra'), False),
        ]
        for args, valid in cases:
            with self.subTest(args=args):
                result = subprocess.run(['/bin/sh', '-c', '. "$DOTFILES_SOURCE/lib/tools-claude.sh"; _claude_row_valid "$@"',
                                         'sh', *args], env=self.env, capture_output=True, text=True)
                self.assertEqual(result.returncode == 0, valid, result.stderr)

    def test_declarations_are_valid(self):
        rows = (ROOT / 'lib/claude-plugins.tsv').read_text().splitlines()
        self.assertEqual(rows[0], 'id\tmarketplace\tcommand\tnpm\tstate\tmin_version')
        for row in rows[1:]:
            fields = row.split('\t')
            self.assertEqual(len(fields), 6, row)
            result = subprocess.run(['/bin/sh', '-c', '. "$DOTFILES_SOURCE/lib/tools-claude.sh"; _claude_row_valid "$@"',
                                     'sh', *fields], env=self.env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, row)


    def test_local_marketplace_matches_declarations(self):
        rows = [r.split('\t') for r in (ROOT / 'lib/claude-plugins.tsv').read_text().splitlines()[1:]]
        local = [r for r in rows if r[1].startswith('./')]
        self.assertTrue(local)
        for plugin_id, source, command, *_ in local:
            name, market = plugin_id.split('@')
            root = ROOT / source
            manifest = json.loads((root / '.claude-plugin/marketplace.json').read_text())
            self.assertEqual(manifest['name'], market)
            entry = next(p for p in manifest['plugins'] if p['name'] == name)
            plugin = json.loads((root / entry['source'] / '.claude-plugin/plugin.json').read_text())
            self.assertEqual(plugin['name'], name)
            self.assertEqual({s['command'] for s in plugin['lspServers'].values()}, {command})


if __name__ == '__main__':
    unittest.main()
