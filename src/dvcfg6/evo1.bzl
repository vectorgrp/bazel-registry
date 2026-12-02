load("cfg6.bzl", "absolute_path")

def _download_args(repository_ctx):
    if repository_ctx.os.name.startswith("windows"):
        return {
            "url": repository_ctx.attr.nupkg_url,
            "sha256": repository_ctx.attr.nupkg_sha256,
            "auth": { repository_ctx.attr.nupkg_url: repository_ctx.attr.nupkg_auth_patterns } if repository_ctx.attr.nupkg_auth_patterns else {},
            "output": "_download_"
        }
    return {
        "url": repository_ctx.attr.url,
        "sha256": repository_ctx.attr.sha256,
        "auth": { repository_ctx.attr.url: repository_ctx.attr.auth_patterns } if repository_ctx.attr.auth_patterns else {},
        "output": "_download_"
    }

def _evo1_archive_impl(repository_ctx):
    folder = repository_ctx.getenv("LOCAL_DVCFG6_EVO1", "_")
    repository_ctx.download_and_extract(**_download_args(repository_ctx))
    if folder == "_":
        if repository_ctx.os.name.startswith("windows"):
            repository_ctx.extract(
                archive = "_download_/tools/archive.zip",
                output = "_"
            )
        else:
            repository_ctx.extract(
                archive = "_download_/data.tar.zst",
                output = "_",
                strip_prefix = "opt/vector-davinci-configurator-classic"
            )
        folder = repository_ctx.path(folder)
    else:
        folder = absolute_path(repository_ctx, folder)
    repository_ctx.delete("_download_")
    repository_ctx.file("BUILD.bazel", """load("@bazel_skylib//:bzl_library.bzl", "bzl_library")
package(default_visibility = ["//visibility:public"])
bzl_library(name = "rules", srcs = ["defs.bzl"])""")
    ext = ".exe" if repository_ctx.os.name.startswith("windows") else ""
    repository_ctx.file("defs.bzl", 'evo1_gui = "{}"'.format(str(folder.get_child("dvcfgui-b", "dvcfgui-b" + ext)).replace("\\", "/")))

evo1_archive = repository_rule(
    doc = "Rule for using a DaVinci Configurator Classic Version 6 Evo1 GUI .nupkg or .deb archive.",
    attrs = {
        "url": attr.string(doc = "URL of the .deb archive."),
        "sha256": attr.string(doc = "SHA256 checksum of the .deb archive."),
        "auth_patterns": attr.string_dict(doc = "Authorization patterns (see [http_archive](https://bazel.build/rules/lib/repo/http#http_archive-auth_patterns))."),
        "nupkg_url": attr.string(doc = "URL of the .nupkg archive."),
        "nupkg_sha256": attr.string(doc = "SHA256 checksum of the .nupkg archive."),
        "nupkg_auth_patterns": attr.string_dict(doc = "Authorization patterns (see [http_archive](https://bazel.build/rules/lib/repo/http#http_archive-auth_patterns)).")
    },
    implementation = _evo1_archive_impl
)
