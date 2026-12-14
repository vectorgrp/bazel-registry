"""Repository rules for fetching dvcfg6 toolchain from remote package"""

AUTH_PATTERN_ATTRS = {
    "auth_patterns": attr.string_dict(doc = "Authorization patterns (see [http_archive](https://bazel.build/rules/lib/repo/http#http_archive-auth_patterns))."),
}

def _toolchain_rule_attrs_str(repository_ctx, os, base_path = None):
    def exe_path(path, required = True):
        if base_path:
            path = "{}/{}".format(base_path, path)
        if os == "linux":
            pass
        elif os == "windows":
            path = path + ".exe"
        else:
            fail("Unsupported platform")
        if not repository_ctx.path(path).exists:
            if required:
                fail("{} not found".format(path))
            return None
        return path

    toolchain_attrs = {
        "core_exe": exe_path("dvcfgcore/dvcfgcore"),
        "cli_exe": exe_path("dvcfg", required = False) or exe_path("dvcfg-b"),
        "gui_exe": exe_path("dvcfgui-b/dvcfgui-b", required = False),
        "xpro_exe": exe_path("ecuxpro/ecuxpro"),
    }

    return "".join(["\n    {} = {},".format(key, json.encode(value)) for key, value in toolchain_attrs.items() if value])

def _pai_version(repository_ctx, libs_dir):
    versions = []
    for path in repository_ctx.path(libs_dir).readdir():
        name = path.basename
        if not (name.startswith("automation-interface-") and name.endswith(".jar")):
            continue
        version = name[len("automation-interface-"):-len(".jar")]
        if "-" in version:   # skip -sources, -beta, -stable, ...
            continue
        versions.append(version)
    if len(versions) != 1:
        fail("Expected exactly one automation-interface-<version>.jar in {}, found: {}".format(libs_dir, sorted(versions)))
    return versions[0]

# todo: replace macro construct with own rule driving single jar / manifest generation binding to toolchain
def _add_pai_macro_def(repository_ctx, base_path = None):
    libs_dir = "dvcfgpai/libs"
    if base_path:
        libs_dir = "{}/{}".format(base_path, libs_dir)
    version = _pai_version(repository_ctx, libs_dir)
    repository_ctx.file("defs.bzl", '''
def _call_with_pai_version(function, **kwargs):
    function(
        pai_version = "{version}",
        **kwargs
    )

script_jar = macro(
    doc = "Rule for setting up a PAI project.",
    inherit_attrs = _script_jar,
    attrs = dict(pai_version = None),
    implementation = lambda **kwargs: _call_with_pai_version(_script_jar, **kwargs),
)

sac = macro(
    doc = """Macro for setting up SaC. The following targets are provided:

- `<name>_dbg`: executable bazel target for running/debugging the SaC code in the IDE.
- `<name>`: The resulting `.arxml` file produced by the code.
""",
    inherit_attrs = _sac,
    attrs = dict(pai_version = None),
    implementation = lambda **kwargs: _call_with_pai_version(_sac, **kwargs),
)
'''.format(version = version))

def _cfg6_remote_toolchain_impl(repository_ctx):
    repository_ctx.download_and_extract(
        url = repository_ctx.attr.url,
        sha256 = repository_ctx.attr.sha256,
        auth = {repository_ctx.attr.url: repository_ctx.attr.auth_patterns} if repository_ctx.attr.auth_patterns else {},
        output = "./",
    )
    repos = []


    build_file_contents = """
load("@rules_cfg6//toolchain:defs.bzl", "cfg6_hermetic_toolchain")
load("@rules_java//java:defs.bzl", "java_plugin", "java_import")
package(default_visibility = ["//visibility:public"])

java_import(
    name = "pai",
    jars = glob(
        include = ["dvcfgpai/libs/*.jar"],
        exclude = ["dvcfgpai/libs/*-sources.jar"],
    ),
    neverlink = True,
)

java_import(
    name = "eac_annotation_processor_deps",
    jars = ["lib/com.vector.cfg.cac.processing.impl.jar"] + glob(
        include = ["dvcfgpai/libs/automation-interface-*.jar"],
        exclude = ["dvcfgpai/libs/automation-interface-*-stable.jar", "dvcfgpai/libs/automation-interface-*-sources.jar"],
    ),
)

java_plugin(
    name = "eac_annotation_processor",
    deps = [":eac_annotation_processor_deps"],
    processor_class = "com.vector.cfg.cac.processing.impl.CaCEntryPointProcessor",
)


cfg6_hermetic_toolchain(
    name = "cfg6_toolchain_config_linux",
    files = glob(["lib/**", "java-linux/**", "ecuxpro/**", "dvcfgdiscovery/**", "dvcfgcore/**", "*"], exclude=["*.exe"], allow_empty=True),
    {linux_attrs}
)

cfg6_hermetic_toolchain(
    name = "cfg6_toolchain_config_windows",
    files = glob(["lib/**", "java-windows/**", "dvcfgui-b/**", "ecuxpro/**", "dvcfgdiscovery/**", "dvcfgcore/**", "*"], allow_empty=True),
    {windows_attrs}
)
    """.format(linux_attrs=_toolchain_rule_attrs_str(repository_ctx, "linux"), windows_attrs=_toolchain_rule_attrs_str(repository_ctx, "windows"))

    for os in ["linux", "windows"]:
        build_file_contents += """
toolchain(
    name = "dvcfg6_toolchain_{os}",
    exec_compatible_with = [
        "@platforms//os:{os}",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":cfg6_toolchain_config_{os}",
    toolchain_type = "@rules_cfg6//toolchain:toolchain_type",
)
""".format(os = os)

    _add_pai_macro_def(repository_ctx)
    repository_ctx.file("BUILD.bazel", build_file_contents)
    repository_ctx.repo_metadata(reproducible = True)

cfg6_remote_toolchain = repository_rule(
    doc = "Repository Rule for creating a toolchain definition for a given DaVinci Configurator Classic Version pointing to the respective execution specific platform repos",
    attrs = dict(
        url = attr.string(doc = "URL of the DaVinci Configurator .zip archive.", mandatory = True),
        sha256 = attr.string(doc = "SHA256 checksum of the package.", mandatory = True),
        **AUTH_PATTERN_ATTRS
    ),
    implementation = _cfg6_remote_toolchain_impl,
)

def _absolute_path(repository_ctx, path):
    is_absolute_or_label = path[0] in ("/", "\\", ":", "@") or (len(path) > 2 and path[1] == ":" and path[2] in ("/", "\\"))
    if not is_absolute_or_label:
        path = str(repository_ctx.workspace_root) + "/" + path

    return repository_ctx.path(path)

def _cfg6_local_toolchain_impl(repository_ctx):
    path = _absolute_path(repository_ctx, repository_ctx.attr.path)
    os = "windows" if repository_ctx.os.name.startswith("windows") else "linux"
    toolchain_attrs_str = _toolchain_rule_attrs_str(repository_ctx, os, path)

    repository_ctx.file("BUILD.bazel", """
load("@rules_java//java:defs.bzl", "java_import", "java_plugin")
load("@rules_cfg6//toolchain:defs.bzl", "cfg6_toolchain")

cfg6_toolchain(
    name = "dvcfg6_toolchain_{os}_config",{toolchain_attrs}
)

toolchain(
    name = "dvcfg6_toolchain_{os}",
    exec_compatible_with = [
        "@platforms//os:{os}",
        "@platforms//cpu:x86_64",
    ],
    toolchain = ":dvcfg6_toolchain_{os}_config",
    toolchain_type = "@rules_cfg6//toolchain:toolchain_type",
)

java_import(
    name = "eac_annotation_processor_deps",
    jars = ["lib/com.vector.cfg.cac.processing.impl.jar"] + glob(
        include = ["dvcfgpai/libs/automation-interface-*.jar"],
        exclude = ["dvcfgpai/libs/automation-interface-*-stable.jar", "dvcfgpai/libs/automation-interface-*-sources.jar"],
    ),
)

java_plugin(
    name = "[":eac_annotation_processor"]",
    deps = ["eac_annotation_processor_deps"],
    processor_class = "com.vector.cfg.cac.processing.impl.CaCEntryPointProcessor",
)

java_import(
    name = "pai",
    jars = glob(
        include = ["dvcfgpai/libs/*.jar"],
        exclude = ["dvcfgpai/libs/*-sources.jar"],
    ),
    neverlink = True,
)
""".format(toolchain_attrs = toolchain_attrs_str, os = os))
    _add_pai_macro_def(repository_ctx)

cfg6_local_toolchain = repository_rule(
    doc = "Repository Rule for creating a toolchain definition for a given DaVinci Configurator Classic Version pointing to a locally installed version.",
    attrs = {
        "path": attr.string(mandatory = True),
        "os": attr.string(),
    },
    implementation = _cfg6_local_toolchain_impl,
)
