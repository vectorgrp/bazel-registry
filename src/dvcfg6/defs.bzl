"""
Bazel module for using a newer version of [DaVinci Configurator Classic Version 6](https://help.vector.com/davinci-configurator-classic/en/latest/user-manual/index.html)
than the minimum required version declared by `rules_cfg6`.

DaVinci Configurator Classic Version 6 `.nupkg` or `.deb` archive is downloaded depending on the execution platform.

Via the repo-scope environment variable `LOCAL_DVCFG6` a locally installed DaVinci Configurator Classic Version 6 can be used:

```
common --repo_env=LOCAL_DVCFG6=<install_folder>
```

or different download URLs can be configured:

```
common --repo_env=LOCAL_DVCFG6=<deb_url>|<nupkg_url>
```

When specifying alternative download URLs for `.deb`s please ensure that the URL ends with the original `.deb`'s file name
(e.g. `vector-davinci-configurator-classic-evo2-cli-eac.deb`) as this name gives a hint on the location of the tool
inside the archive.
"""
load("@dvcfg6_bridge_gui//:defs.bzl", _evo1_gui = "evo1_gui")

"""
The Evo1 GUI executable of the @dvcfg6_bridge_gui archive, re-exported for opening projects in Evo1.
"""
evo1_gui = _evo1_gui
