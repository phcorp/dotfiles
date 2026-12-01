# fzf-tab

Source: https://github.com/Aloxaf/fzf-tab
Version: v1.3.0
Commit: d7e0234614dbe5369fdd760907d12c0e05a4dccc

Shell runtime and lib files are unmodified except for one unreleased upstream fix:

- `lib/-ftb-fzf`: upstream commit e394092c17 ("fix: the dd workaround is no
  longer needed") removes the `dd iflag=nonblock` typeahead read that blocks on
  a PTY with uutils coreutils `dd` (Ubuntu 26.04), fzf-tab issue #578.

Both upstream licenses are retained.
The optional compiled module and its build sources are not bundled.
Update by replacing these files from a reviewed upstream release.
