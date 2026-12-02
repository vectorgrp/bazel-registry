"""
Bazel module for using a newer version of [DaVinci Configurator Classic Version 6](https://help.vector.com/davinci-configurator-classic/en/latest/user-manual/index.html)
than the minimum required version declared by `rules_cfg6`.
"""
load("@dvcfg6_bridge_gui//:defs.bzl", _evo1_gui = "evo1_gui")

"""
The Evo1 GUI executable of the @dvcfg6_bridge_gui archive, re-exported for opening projects in Evo1.
"""
evo1_gui = _evo1_gui
