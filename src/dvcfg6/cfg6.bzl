def get_bash(repository_ctx):
    return repository_ctx.getenv("BAZEL_SH", "bash")

def _is_absolute(s):
    return s.startswith("/") or s.startswith("\\") or (len(s) > 2 and s[1] == ":" and (s[2] == "/" or s[2] == "\\"))

def absolute_path(repository_ctx, s):
    return repository_ctx.path(s) if _is_absolute(s) else repository_ctx.path(str(repository_ctx.workspace_root) + "/" + s)

_Cfg6ToolProvider = provider()

def _cfg6_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(cfg6 = _Cfg6ToolProvider(
        cli = ctx.attr.cli,
        xpro = ctx.attr.xpro,
        core = ctx.attr.core,
        files = depset(ctx.files.cfg6_files),
        settings_patcher = ctx.attr.settings_patcher[DefaultInfo].files_to_run,
        differ = ctx.attr.differ
    ))]

cfg6_toolchain = rule(
    implementation = _cfg6_toolchain_impl,
    attrs = {
        "cli": attr.label(doc = "The DaVinci Configurator CLI executable.", allow_single_file = True, mandatory = True),
        "xpro": attr.label(doc = "The ECU extract processor executable.", allow_single_file = True, mandatory = True),
        "core": attr.label(doc = "The DaVinci Configurator core executable.", allow_single_file = True, mandatory = True),
        "cfg6_files": attr.label_list(doc = "All files of the CFG6 installation, declared as tools of every action using one of the executables.", allow_files = True, mandatory = True),
        "settings_patcher": attr.label(executable = True, mandatory = True, cfg = "exec"),
        "differ": attr.label(mandatory = True)
    }
)

def _host_is_windows(repository_ctx):
    return repository_ctx.os.name.startswith("windows")

def _cfg6_repo_files(repository_ctx, is_windows_distribution):
    ext = ".exe" if is_windows_distribution else ""
    if is_windows_distribution == _host_is_windows(repository_ctx):
        _initialize_installation(repository_ctx, ext)
    repository_ctx.template("BUILD.bazel", Label("cfg6_BUILD_template.bzl"), substitutions = { ".exe": ext })

def _initialize_installation(repository_ctx, ext):
    java = "_/java-win/bin/java.exe" if ext else "_/java-linux/bin/java"
    cli = repository_ctx.path("_/dvcfg" + ext)
    if ext:
        ret = repository_ctx.execute([cli, "initialize-installation"])
        if ret.return_code != 0:
            fail("dvcfg initialize-installation failed:\n" + ret.stdout + ret.stderr)
        ret = repository_ctx.execute([get_bash(repository_ctx), "-c", str(cli) + ' -v'])
        if ret.return_code != 0:
            fail("""
ERROR: Failed to call DaVinci Configurator Classic Version 6 using '{}'.
Please configure a bash capable of windows-style paths in BAZEL_SH repo-env variable.
E.g. in .bazelrc: common:windows --repo_env=BAZEL_SH='<path>'

""".format(get_bash(repository_ctx)) + ret.stdout + ret.stderr)
    else:
        _retry(
            lambda: repository_ctx.execute([java, "-XX:+UseCompactObjectHeaders", "-Xshare:dump"]),
            "CDS archive creation",
            10,
            lambda: repository_ctx.path("_/java-linux/lib/server/classes_coh.jsa").exists,
            True
        )
        _retry(
            lambda: repository_ctx.execute([cli, "initialize-installation"]),
            "dvcfg initialize-installation",
            10,
            lambda: repository_ctx.execute(["test", "-s", "./_/dvcfg.aot"]).return_code == 0
        )

def _retry(call, description, retries, done, tolerate_failure = False):
    for _ in range(retries):
        ret = call()
        if ret.return_code == 0 and done():
            return
    if not tolerate_failure:
        fail("{} failed:\n{}{}".format(description, ret.stdout, ret.stderr))

def _cfg6_archive_impl(repository_ctx):
    is_windows_distribution = repository_ctx.attr.url.endswith(".nupkg")
    path_or_urls = repository_ctx.getenv("LOCAL_DVCFG6", "").split("|")
    url = repository_ctx.attr.url
    if len(path_or_urls) == 1:
        if path_or_urls[0] and is_windows_distribution == _host_is_windows(repository_ctx):
            _local_cfg6_at_path(repository_ctx, path_or_urls[0])
            return
    elif is_windows_distribution:
        url = path_or_urls[0] if path_or_urls[0].endswith(".nupkg") else path_or_urls[1]
    else:
        url = path_or_urls[0] if path_or_urls[0].endswith(".deb") else path_or_urls[1]
    repository_ctx.download_and_extract(
        url = url,
        sha256 = repository_ctx.attr.sha256 if url == repository_ctx.attr.url else "",
        auth = { url: repository_ctx.attr.auth_patterns } if repository_ctx.attr.auth_patterns else {},
        output = "_download_"
    )
    if is_windows_distribution:
        repository_ctx.extract(
            archive = "_download_/tools/archive.zip",
            output = "_"
        )
    else:
        prefix = repository_ctx.attr.url
        prefix = prefix[prefix.rindex("/") + len("vector-davinci-configurator-classic") + 1:-4].replace("-", "/")
        repository_ctx.extract(
            archive = "_download_/data.tar.zst",
            output = "_",
            strip_prefix = "opt/vector-davinci-configurator-classic" + prefix
        )
    repository_ctx.delete("_download_")
    _cfg6_repo_files(repository_ctx, is_windows_distribution)

cfg6_archive = repository_rule(
    doc = """Rule for using a DaVinci Configurator Classic Version 6 archive of one execution platform: a .nupkg for `windows`, a .deb for `linux`.
Use a locally installed DaVinci Configurator Classic Version 6 instead of the archive of the host platform with `--repo_env=LOCAL_DVCFG6='<path>'`.""",
    attrs = {
        "url": attr.string(doc = "URL of the DaVinci Classic Configurator Version 6 archive."),
        "sha256": attr.string(doc = "SHA256 checksum of the DaVinci Classic Configurator Version 6 archive."),
        "auth_patterns": attr.string_dict(doc = "Authorization patterns (see [http_archive](https://bazel.build/rules/lib/repo/http#http_archive-auth_patterns)).")
    },
    implementation = _cfg6_archive_impl
)

def _local_cfg6_at_path(repository_ctx, s):
    repository_ctx.symlink(absolute_path(repository_ctx, s), "_")
    _cfg6_repo_files(repository_ctx, _host_is_windows(repository_ctx))

def _local_cfg6_impl(repository_ctx):
    _local_cfg6_at_path(repository_ctx , repository_ctx.attr.path)

local_cfg6 = repository_rule(
    doc = "Rule for using a local DaVinci Configurator Classic Version 6 installation.",
    attrs = {
        "path": attr.string(doc = "Path (absolute or relative to workspace root) of the dvcfg install folder.", mandatory = True)
    },
    implementation = _local_cfg6_impl
)
