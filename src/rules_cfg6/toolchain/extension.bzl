"""Module extension for loading DaVinci Configurator Classic 6 as toolchain."""

load(":repo.bzl", "AUTH_PATTERN_ATTRS", "cfg6_local_toolchain", "cfg6_remote_toolchain")

def _cfg6_toolchain_impl(module_ctx):
    # todo handle deduplicates / conflicts

    for module in module_ctx.modules:
        for remote_attrs in module.tags.remote:
            cfg6_remote_toolchain(
                name = "cfg{version}_remote".format(version = remote_attrs.version),
                url = remote_attrs.url,
                sha256 = remote_attrs.sha256,
                auth_patterns = remote_attrs.auth_patterns,
            )

        for local_attrs in module.tags.local:
            os = local_attrs.os or module_ctx.os.name
            cfg6_local_toolchain(
                name = "cfg{version}_local".format(version = local_attrs.version),
                path = local_attrs.path,
                os = os,
            )

_remote_toolchain_tag_class = tag_class(
    doc = "DaVinci Configurator Classic Version 6 toolchain loaded from remote archive repository.",
    attrs = dict(
        AUTH_PATTERN_ATTRS,
        version = attr.string(doc = "Version of the release.", mandatory = True),
        url = attr.string(doc = "Url to Cfg6 archive."),
        sha256 = attr.string(doc = "Cfg6 SHA256 archive checksum for Windows."),
    ),
)

_local_toolchain_tag_class = tag_class(
    doc = "DaVinci Configurator Classic Version 6 toolchain locally installed.",
    attrs = {
        "version": attr.string(doc = "Version of the release.", mandatory = True),
        "path": attr.string(mandatory = True, doc = "Absolute root path to the installation."),
        "os": attr.string(),
    },
)

cfg6_toolchain = module_extension(
    doc = "Module extension for using DaVinci projects in the Bazel pipeline.",
    implementation = _cfg6_toolchain_impl,
    tag_classes = {
        "remote": _remote_toolchain_tag_class,
        "local": _local_toolchain_tag_class,
    },
)
