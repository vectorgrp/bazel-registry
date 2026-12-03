load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_java//java:defs.bzl", "java_library")
load("@rules_java//java:java_single_jar.bzl", "java_single_jar")
load("@rules_java//java/common/rules:java_library.bzl", "JAVA_LIBRARY_ATTRS")
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")

def encode_eac_arg(arg):
    """JSON-encoding for EaC command line arguments.

    If the code takes a command line argument use this method to obtain a correctly encoded string to use in the command line call running the code.

    Args:
        arg: the argument passed to the code as JSON (using `json.encode`).

    Returns:
        a string containing the JSON-encoded argument.
        Insert this in the command line running the code directly after (no spaces) the path to the .jar file. E.g.:
        ```
        apply_command(
            name = "as_code",
            project = ":upstream",
            command = "{dvcfg} eac {-b} {-p} {-c}" + encode_eac_arg({ "my": "arg" }),
            inputs = { "-c": ":jar" },
        )
        ```
    """
    return "//" + json.encode(json.encode(arg).replace("{", "{{").replace("}", "}}"))

def default_http_archive_attrs(archive_name, *mutex_attrs):
    return {
        "url": attr.string(doc = "URL of the {} archive.{}".format(archive_name, " Mutually exclusive with `{}`.".format("`, `".join(mutex_attrs)) if mutex_attrs else ""), mandatory = len(mutex_attrs) == 0),
        "sha256": attr.string(doc = "SHA256 checksum of the {} archive.".format(archive_name)),
        "auth_patterns": attr.string_dict(doc = "Authorization patterns (see [http_archive](https://bazel.build/rules/lib/repo/http#http_archive-auth_patterns)).")
    }

def download_and_extract(repository_ctx, output, **kwargs):
    url = kwargs.get("url")
    if not url:
        url = repository_ctx.attr.url
    sha256 = kwargs.get("sha256")
    if not sha256 and hasattr(repository_ctx.attr, "sha256"):
        sha256 = repository_ctx.attr.sha256
    auth_patterns = kwargs.get("auth_patterns")
    if auth_patterns == None and hasattr(repository_ctx.attr, "auth_patterns"):
        auth_patterns = repository_ctx.attr.auth_patterns
    repository_ctx.download_and_extract(
        url = url,
        sha256 = sha256,
        auth = { url: auth_patterns } if auth_patterns else {},
        output = output
    )

def single_file_from_target(target):
    l = target[DefaultInfo].files.to_list()
    if len(l) != 1:
        fail("Expected exactly one file from {} but got {}.".format(target.label, len(l)))
    return l[0]

def get_bash(repository_ctx):
    return repository_ctx.getenv("BAZEL_SH", "bash")

def _is_absolute(s):
    return s.startswith("/") or s.startswith("\\") or (len(s) > 2 and s[1] == ":" and (s[2] == "/" or s[2] == "\\"))

def absolute_path(repository_ctx, s):
    return repository_ctx.path(s) if _is_absolute(s) else repository_ctx.path(str(repository_ctx.workspace_root) + "/" + s)

Cfg6ToolProvider = provider()

ScriptTaskProvider = provider()

DvProjectProvider = provider()

def _parse_env_entry(entry):
    k, sep, v = entry.partition("=")
    if not sep or not k or k[0].isdigit() or not k.replace("_", "a").isalnum():
        fail("Expected KEY=VALUE for --@rules_cfg6//:env, got: " + entry)
    return k, v

env_flag = rule(
    doc = "Repeatable `KEY=VALUE` flag for environment variables applied to every call of a DaVinci Configurator executable.",
    implementation = lambda ctx: BuildSettingInfo(value = dict([_parse_env_entry(e) for e in ctx.build_setting_value])),
    build_setting = config.string_list(flag = True, repeatable = True)
)

_ENV_FLAG_ATTR = { "_env_flag": attr.label(default = Label(":env"), providers = [BuildSettingInfo]) }

def _cfg6_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(cfg6 = Cfg6ToolProvider(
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

def _version_from_pai_jar(path):
    result = path.basename
    if (result.startswith("automation-interface-") and result.endswith(".jar")):
        result = result[len("automation-interface-"):len(result) - 4]
        if (result.find("-") == -1):
            return result

def _pai_version(repository_ctx):
    libs_folder = repository_ctx.path("_/dvcfgpai/libs")
    for path in libs_folder.readdir():
        v = _version_from_pai_jar(path)
        if (v):
            return v
    fail("Failed to read PAI version from jars in {}.".format(libs_folder))

def _cfg6_repo_files(repository_ctx):
    is_windows = repository_ctx.os.name.startswith("windows")
    ext, java = (".exe", "_/java-win/bin/java.exe") if is_windows else ("", "_/java-linux/bin/java")
    cli = repository_ctx.path("_/dvcfg" + ext)
    if is_windows:
        ret = repository_ctx.execute([cli, "initialize-installation"])
        if ret.return_code != 0:
            fail("dvcfg initialize-installation failed:\n" + ret.stdout + ret.stderr)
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
    ret = repository_ctx.execute([get_bash(repository_ctx), "-c", str(cli) + ' -v'] if is_windows else [cli, "-v"])
    if ret.return_code != 0:
        if is_windows:
            fail("""
ERROR: Failed to call DaVinci Configurator Classic Version 6 using '{}'.
Please configure a bash capable of windows-style paths in BAZEL_SH repo-env variable.
E.g. in .bazelrc: common:windows --repo_env=BAZEL_SH='<path>'

""".format(get_bash(repository_ctx)) + ret.stdout + ret.stderr)
        fail("Failed to detect DaVinci Configurator Classic version:\n" + ret.stdout + ret.stderr)
    if not repository_ctx.getenv("DVCFG_SKIP_VERSION_CHECK"):
        min_version = [6, 5]
        actual = ret.stdout.strip().lstrip("v").split(".")
        if len(actual) == 0 or [v for v in actual if not v.isdigit()] or int(actual[0]) != min_version[0]:
            _fail_incompatible_version(min_version, ret.stdout)
        i = 0
        for v in actual:
            if int(v) < min_version[i]:
                _fail_incompatible_version(min_version, ret.stdout)
            i += 1
            if i == len(min_version):
                break
    repository_ctx.template("BUILD.bazel", Label("cfg6_BUILD_template.bzl"), substitutions = { ".exe": ext })
    repository_ctx.template("defs.bzl", Label("cfg6_defs_template.bzl"))
    repository_ctx.template("rules.bzl", Label("cfg6_rules_template.bzl"), substitutions = { "CFG6_PAI_VERSION": _pai_version(repository_ctx) })

def _retry(call, description, retries, done, tolerate_failure = False):
    for _ in range(retries):
        ret = call()
        if ret.return_code == 0 and done():
            return
    if not tolerate_failure:
        fail("{} failed:\n{}{}".format(description, ret.stdout, ret.stderr))

def _fail_incompatible_version(required, actual):
    fail("Incompatible DaVinci Configurator Classic version {}. Current rules_cfg6 require {}. Please update DaVinci Configurator Classic.".format(actual.strip(), ".".join([str(v) for v in required])))

def _cfg6_archive_impl(repository_ctx):
    local_dvcfg6 = repository_ctx.getenv("LOCAL_DVCFG6")
    if local_dvcfg6:
        _local_cfg6_at_path(repository_ctx, local_dvcfg6)
        return
    if repository_ctx.os.name.startswith("windows"):
        download_and_extract(repository_ctx, "_download_", url = repository_ctx.attr.nupkg_url, sha256 = repository_ctx.attr.nupkg_sha256, auth_patterns = repository_ctx.attr.nupkg_auth_patterns)
        repository_ctx.extract(
            archive = "_download_/tools/archive.zip",
            output = "_"
        )
    else:
        prefix = repository_ctx.attr.url
        prefix = prefix[prefix.rindex("/") + len("vector-davinci-configurator-classic") + 1:-4].replace("-", "/")
        download_and_extract(repository_ctx, "_download_")
        repository_ctx.extract(
            archive = "_download_/data.tar.zst",
            output = "_",
            strip_prefix = "opt/vector-davinci-configurator-classic" + prefix
        )
    repository_ctx.delete("_download_")
    _cfg6_repo_files(repository_ctx)

cfg6_archive = repository_rule(
    doc = "Rule for using a DaVinci Configurator Classic Version 6 .nupkg or .deb archive. Use a locally installed DaVinci Configurator Classic Version 6 with `--repo_env=LOCAL_DVCFG6='<path>'`.",
    attrs = { "nupkg_" + k: v for k, v in default_http_archive_attrs(".nupkg", "url").items() } | default_http_archive_attrs(".deb", "nupkg_url"),
    implementation = _cfg6_archive_impl
)

def _local_cfg6_at_path(repository_ctx, s):
    repository_ctx.symlink(absolute_path(repository_ctx, s), "_")
    _cfg6_repo_files(repository_ctx)

def _local_cfg6_impl(repository_ctx):
    _local_cfg6_at_path(repository_ctx , repository_ctx.attr.path)

local_cfg6 = repository_rule(
    doc = "Rule for using a local DaVinci Configurator Classic Version 6 installation.",
    attrs = {
        "path": attr.string(doc = "Path (absolute or relative to workspace root) of the dvcfg install folder.", mandatory = True)
    },
    implementation = _local_cfg6_impl
)

_BSW_PKG_ATTR = { "bsw_pkg": attr.label(doc = "The BSW package.", allow_files = True, mandatory = True) }

def _runfiles(ctx, dict):
    return ctx.runfiles(files = _input_files(dict), transitive_files = ctx.toolchains[":toolchain_type"].cfg6.files)

def _uses_cfg6(dict):
    return "xpro" in dict or "dvcfg" in dict or "core" in dict

def _export_env(ctx):
    exports = "\n".join([
        "export {name}='{value}'".format(name = k, value = v.replace("'", "'\\''").replace("{", "{{").replace("}", "}}"))
        for k, v in ctx.attr._env_flag[BuildSettingInfo].value.items()
    ])
    return ("\n" + exports + "\n") if exports else ""

def _script(ctx, name, cmd, build, dict):
    script = ctx.actions.declare_file(name)
    ctx.actions.write(script, 'set -euo pipefail\n' + cmd.format(**_format_dict(ctx, dict, build)), is_executable = True)
    return script

def _run_shell(ctx, out, script_content, dict, env, script_name = None, additional_tools = None):
    script = _script(ctx, script_name or ctx.label.name + ".sh", script_content, True, dict)
    tools = additional_tools
    if tools:
        tools.append(script)
    else:
        tools = [script]
    if _uses_cfg6(dict):
        tools.append(ctx.toolchains[":toolchain_type"].cfg6.files)
    ctx.actions.run_shell(outputs = [out], inputs = _input_files(dict), tools = tools, command = "./" + script.path, env = (env | ctx.attr._env_flag[BuildSettingInfo].value) if env else ctx.attr._env_flag[BuildSettingInfo].value, use_default_shell_env = True)
    return DefaultInfo(files = depset([out]))

def _generate_foundation_layer_script_impl(ctx):
    includelist, substitution = (' {--includelist}', { "--includelist": ctx.attr.filter }) if ctx.attr.filter else ("", {})
    dict = { "core": ctx.toolchains[":toolchain_type"].cfg6.core, _bsw_pkg: ctx.attr.bsw_pkg, "-o": ctx.attr.output } | substitution
    script = _script(ctx, ctx.label.name + ".sh", _export_env(ctx) + '{core} -application com.vector.cfg.bswmdmgen.app.flApplication {-b} --force {-o}' + includelist, False, dict)
    return [DefaultInfo(executable = script, runfiles = _runfiles(ctx, dict))]

generate_foundation_layer_script = rule(
    attrs = _BSW_PKG_ATTR | _ENV_FLAG_ATTR | {
        "output": attr.label(doc = "The destination folder for generated sources.", allow_single_file = True, mandatory = True),
        "filter": attr.label(doc = "Optional filter file containing the definition-references of all modules to be generated, separated by newlines. If this is not provided all modules of the BSW package are generated.", allow_single_file = True)
    },
    implementation = _generate_foundation_layer_script_impl,
    toolchains = [":toolchain_type"]
)

def _includelist_template_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name.removesuffix("_template") + ".txt")
    dict = { "core": ctx.toolchains[":toolchain_type"].cfg6.core, _bsw_pkg: ctx.attr.bsw_pkg, "out": out.path }
    return [_run_shell(ctx, out, "{core} -application com.vector.cfg.bswmdmgen.app.flApplication generate-includelist-template {-b} -o '{out}'", dict, _exclusive_label(ctx))]

includelist_template = rule(
    attrs = _BSW_PKG_ATTR | _ENV_FLAG_ATTR,
    implementation = _includelist_template_impl,
    toolchains = [":toolchain_type"]
)

def _generate_foundation_layer_impl(name, visibility, tags, bsw_pkg, **kwargs):
    script_name = name + "_script"
    generate_foundation_layer_script(
        name = script_name,
        bsw_pkg = bsw_pkg,
        visibility = ["//visibility:private"],
        tags = ["no-ide"],
        **kwargs
    )
    sh_binary(
        name = name,
        srcs = [script_name],
        use_bash_launcher = True,
        visibility = visibility,
        tags = tags
    )
    includelist_template(
        name = name + "_includelist_template",
        bsw_pkg = bsw_pkg,
        visibility = visibility,
        tags = tags
    )

generate_foundation_layer = macro(
    doc = """Macro for generating the foundation layer API sources via `bazel run //:<name>`.

To generate only some modules of the BSW package, build the includelist template via `bazel build //:<name>_includelist_template`.
It lists the definition-references of all modules of the BSW package and is written to `bazel-bin/<package>/<name>_includelist.txt`.
Copy it into the workspace, remove the modules not needed (or comment them out with `#`) and pass the copy as `filter`.""",
    inherit_attrs = generate_foundation_layer_script,
    implementation = _generate_foundation_layer_impl
)

def _script_jar_impl(name, pai_version, script_classes, allow_beta, tags, visibility, **kwargs):
    lib_name = name + "_lib"
    java_library(
        name = lib_name,
        **kwargs
    )
    java_single_jar(
        name = name,
        deps = [lib_name],
        deploy_manifest_lines = [
            "DvCfg-AutomationInterfaceJars-Compile-Version: " + pai_version,
            "Automation-Classes: " + ",".join(script_classes),
            "DvCfg-AutomationInterface-AllowBetaApiUsage: " + ("true" if allow_beta else "false")
        ],
        tags = tags,
        visibility = visibility
    )

script_jar = macro(
    doc = "Internal macro for setting up a PAI project.",
    attrs = dict({ k: v for k, v in JAVA_LIBRARY_ATTRS.items() if not k.startswith("_") },
        pai_version = attr.string(mandatory = True, configurable = False),
        script_classes = attr.string_list(doc = "ScriptFactory class names.", mandatory = True, allow_empty = False, configurable = False),
        tags = attr.string_list(doc = "[Inherited rule attribute](https://bazel.build/reference/be/common-definitions#common-attributes)", configurable = False),
        allow_beta = attr.bool(doc = "Whether to allow usage of beta PAI APIs.", configurable = False)
    ),
    implementation = _script_jar_impl
)

def _exclusive_label(ctx):
    return { "DVCFG_EXCLUSIVE_LABEL": str(ctx.label) }

_PRIMITIVE_TYPE = type("")
_LIST_TYPE = type([])

def _system_extract_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".arxml")
    dict = { "xpro": ctx.toolchains[":toolchain_type"].cfg6.xpro, "-i": ctx.attr.src, "ecu": ctx.attr.ecu or ctx.label.name, "out": out.path }
    return [_run_shell(ctx, out, "{xpro} extract-sysd {-i} -e {ecu} '{out}'", dict, _exclusive_label(ctx))]

system_extract = rule(
    doc = "Rule for extracting a given ECU from a system description.",
    attrs = _ENV_FLAG_ATTR | {
        "src": attr.label(doc = "The system description .arxml files from which to extract the given ECU.", allow_files = [".arxml"], mandatory = True),
        "ecu": attr.string(doc = "The ECU to extract from the given system description (defaults to rule name).")
    },
    implementation = _system_extract_impl,
    toolchains = [":toolchain_type"]
)

def _merged_extract_impl(ctx):
    xpro = ctx.toolchains[":toolchain_type"].cfg6.xpro
    out = ctx.actions.declare_file(ctx.label.name + ".arxml")
    dict = { "xpro": xpro, "-i": ctx.attr.src, "out": out.path }
    return [_run_shell(ctx, out, "{xpro} merge {-i} '{out}'", dict, _exclusive_label(ctx))]

merged_extract = rule(
    doc = "Rule for merging multiple .arxml files into an ECU extract.",
    attrs = _ENV_FLAG_ATTR | {
        "src": attr.label(doc = "The .arxml files to merge into one ECU extract.", allow_files = [".arxml"], mandatory = True),
    },
    implementation = _merged_extract_impl,
    toolchains = [":toolchain_type"]
)

def _variant_extract_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".arxml")
    cmd = '{xpro} variant-merge {-m} -e {_evs} '
    for variant in ctx.attr.srcs.keys():
        cmd += '-f {v}={{{v}}} '.format(v = variant)
    dict = _check_keys({ "xpro": ctx.toolchains[":toolchain_type"].cfg6.xpro, "-m": ctx.attr.config, "_evs|,": ctx.attr.evs, "_out": out.path }, ctx.attr.srcs)
    return [_run_shell(ctx, out, cmd + '"{_out}"', dict, _exclusive_label(ctx))]

variant_extract = rule(
    doc = "Rule for creating a variant ECU extract from invariant extracts.",
    attrs = _ENV_FLAG_ATTR | {
        "evs": attr.label(doc = "The .arxml files containing the EvaluatedVariantSet.", allow_files = [".arxml"], mandatory = True),
        "srcs": attr.string_keyed_label_dict(doc = 'One extract file for each variant in the EvaluatedVariantSet. E.g.: { "VariantA": ":ExtractA", ... }', allow_files = [".arxml"], allow_empty = False, mandatory = True),
        "config": attr.label(doc = "The merge configuration .xml file.", allow_single_file = [".xml"], mandatory = True)
    },
    implementation = _variant_extract_impl,
    toolchains = [":toolchain_type"]
)

def _task_name(task):
    return task[ScriptTaskProvider].task_name.replace('"', '\\"')

def _task_args(ctx):
    dict = {}
    cmd = ""
    for task in ctx.attr.tasks:
        task_provider = task[ScriptTaskProvider]
        args = " ".join(['\\"' + arg.replace('"', '\\\\"') + '\\"' for arg in task_provider.args])
        dict = dict | { k + '|\\" \\"--{}='.format(k): v for k, v in task_provider.file_args.items() }
        for k in task_provider.file_args.keys():
            args = args + (" " if args else "") + '\\"--{k}={{{k}}}\\"'.format(k = k)
        if args:
            cmd += ' -a "{}" -a "{}"'.format(_task_name(task), args)
    return dict, cmd

def _script_patched_arxml_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".arxml")
    args_dict, args = _task_args(ctx)
    dict = args_dict | {
        "xpro": ctx.toolchains[":toolchain_type"].cfg6.xpro,
        "src": ctx.files.srcs[0].path,
        "evs":  " -e '{}'".format("','".join([file.path for file in ctx.files.srcs[1:]])) if len(ctx.files.srcs) > 1 else "",
        "scripts|,": ctx.attr.tasks,
        "tasks": "','".join([_task_name(task) for task in ctx.attr.tasks]),
        "out": out.path,
        "_": ctx.attr.srcs
    }
    return [_run_shell(ctx, out, "{xpro} run-script -i '{src}'{evs} -l '{scripts}' -t '{tasks}'" + args + " '{out}'", dict, _exclusive_label(ctx))]

_SCRIPT_PATCHED_ARXML_ATTRS = {
    "srcs": attr.label_list(doc = "The .arxml files to be patched.", allow_files = [".arxml"], default = [Label("empty.arxml")]),
    "tasks": attr.label_list(doc = 'The tasks to execute (see [script_task](#script_task)).', providers = [ScriptTaskProvider], allow_empty = False, mandatory = True)
}

script_patched_arxml = rule(
    doc = "Rule for patching .arxml file content by applying a script task.",
    attrs = _SCRIPT_PATCHED_ARXML_ATTRS | _ENV_FLAG_ATTR,
    implementation = _script_patched_arxml_impl,
    toolchains = [":toolchain_type"]
)

def _arxml_patcher_src_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".java")
    ctx.actions.expand_template(
        template = ctx.file._template,
        output = out,
        substitutions = {
            "ArxmlPatcher": ctx.label.name,
            "// CALL": ctx.attr.call
        }
    )
    return [DefaultInfo(files = depset([out]))]

_CALL_ATTR = attr.string(doc = "The task call. Must be self-contained (i.e. not requiring any imports). E.g.: call a zero-argument public static void method using a fully qualified class name.", mandatory = True)

arxml_patcher_src = rule(
    doc = "Internal rule for creating a .java file defining a task to be used in `script_patched_arxml`.",
    attrs = {
        "call": _CALL_ATTR,
        "_template": attr.label(default = Label("ArxmlPatcher.java"), allow_single_file = True)
    },
    implementation = _arxml_patcher_src_impl
)

def _arxml_patch_impl(name, srcs, call, visibility, **kwargs):
    arxml_patcher_src_name = name + "_arxml_patcher_src"
    arxml_patcher_src(
        name = arxml_patcher_src_name,
        call = call
    )
    script_jar_name = name + "_script_jar"
    script_jar(
        name = script_jar_name,
        script_classes = [arxml_patcher_src_name],
        srcs = srcs + [arxml_patcher_src_name],
        **kwargs
    )
    script_task(
        name = name,
        script = script_jar_name,
        task_name = "patch",
        visibility = visibility
    )

arxml_patch = macro(
    doc = "Macro for creating a task to be used in rule `script_patched_arxml`.",
    inherit_attrs = script_jar,
    attrs = {
        "script_classes": None,
        "srcs": attr.label_list(doc = "[Inherited rule attribute](https://bazel.build/reference/be/java#java_library)", configurable = False),
        "call": _CALL_ATTR
    },
    implementation = _arxml_patch_impl
)

def _extract_evs_impl(name, pai, pai_version, short_name_path, **kwargs):
    arxml_patch_name = name + "_arxml_patch"
    arxml_patch(
        name = arxml_patch_name,
        srcs = [Label("EvsExtractor.java")],
        call = 'EvsExtractor.run("{}")'.format(short_name_path),
        deps = [pai],
        pai_version = pai_version
    )
    script_patched_arxml(
        name = name,
        tasks = [arxml_patch_name],
        **kwargs
    )

_PATCHER_MACRO_ATTRS = {
   "srcs": _SCRIPT_PATCHED_ARXML_ATTRS["srcs"],
   "pai": attr.label(mandatory = True, configurable = False),
   "pai_version": attr.string(mandatory = True, configurable = False)
}

extract_evs = macro(
    doc = "Internal macro for extracting a single EvaluatedVariantSet from an .arxml file containing multiple EvaluatedVariantSets.",
    attrs = dict(_PATCHER_MACRO_ATTRS, short_name_path = attr.string(doc = "The short name path of the EvaluatedVariantSet to extract.", mandatory = True, configurable = False)),
    implementation = _extract_evs_impl
)

def _merged_arxml_impl(name, pai, pai_version, **kwargs):
    arxml_patch_name = name + "_no_patch"
    arxml_patch(
        name = arxml_patch_name,
        call = "// JUST MERGE - NO PATCH",
        deps = [pai],
        pai_version = pai_version
    )
    script_patched_arxml(
        name = name,
        tasks = [arxml_patch_name],
        **kwargs
    )

merged_arxml = macro(
    doc = "Internal macro for merging .arxml files.",
    attrs = _PATCHER_MACRO_ATTRS,
    implementation = _merged_arxml_impl
)

def _script_task_impl(ctx):
    return [
        DefaultInfo(files = depset([ctx.file.script])),
        ScriptTaskProvider(task_name = ctx.attr.task_name or ctx.label.name, args = ctx.attr.args, file_args = ctx.attr.file_args)
    ]

script_task = rule(
    doc = "Rule for selecting a script task from a script and optionally provide command line arguments for the task.",
    attrs = {
        "script": attr.label(doc = 'Location of the script (".dv.groovy" file, ".jar" file or folder).', allow_single_file = True, mandatory = True),
        "task_name": attr.string(doc = "The task name (defaults to rule name)."),
        "args": attr.string_list(doc = "Optional arguments for the script task."),
        "file_args": attr.string_keyed_label_dict(doc = "Optional file arguments for the script task (keys are arg names).", allow_files = True)
    },
    implementation = _script_task_impl
)

def _create_project_script_impl(ctx):
    dict = { "dvcfg": ctx.toolchains[":toolchain_type"].cfg6.cli, _bsw_pkg: ctx.attr.bsw_pkg, "name": ctx.attr.dvjson_name, "folder": ctx.label.package }
    script = _script(ctx, ctx.label.name + ".sh", _export_env(ctx) + '{dvcfg} project create {-b} --project-name {name} -o "$BUILD_WORKSPACE_DIRECTORY/{folder}"', False, dict)
    return [DefaultInfo(executable = script, runfiles = _runfiles(ctx, dict))]

create_project_script = rule(
    attrs = _BSW_PKG_ATTR | _ENV_FLAG_ATTR | { "dvjson_name": attr.string(mandatory = True) },
    implementation = _create_project_script_impl,
    toolchains = [":toolchain_type"]
)

def _dvjson_impl(name, bsw_pkg, **kwargs):
    script_name = name + "_create_script"
    create_project_script(
        name = script_name,
        bsw_pkg = bsw_pkg,
        dvjson_name = name
    )
    sh_binary(
        name = name + "_create",
        srcs = [script_name],
        use_bash_launcher = True
    )
    native.exports_files([name + ".dvjson"])

dvjson = macro(
    doc = """Macro for declaring a DaVinci project.

Best instantiated within an otherwise empty package, like this:

```starlark
load("@rules_cfg6//:defs.bzl", "dvjson")
dvjson(
    name = "myecu",
    bsw_pkg = "@sip_myecu//:bsw_pkg",
)
```

Now `bazel run //:myecu` will create a new project
See [hybrid](#hybrid) on how to use this project in the pipeline.""",
    attrs = _BSW_PKG_ATTR,
    implementation = _dvjson_impl
)

_DBG_SCRIPT_NAME_POSTFIX = "_dbg_script"

def _app_design_dbg_script_impl(ctx):
    args_dict, args = _task_args(ctx)
    dict = args_dict | { "xpro": ctx.toolchains[":toolchain_type"].cfg6.xpro, "input| -e ": ctx.attr.srcs, "-l": ctx.attr.tasks, "task": ctx.attr.task_name, "pkg": ctx.label.package, "name": ctx.label.name[:-len(_DBG_SCRIPT_NAME_POSTFIX)] }
    script = _script(ctx, ctx.label.name + ".sh", _export_env(ctx) + "{xpro} run-script -i {input} {-l} -t '{task}'" + args + ' "$BUILD_WORKSPACE_DIRECTORY/{pkg}/{name}.arxml"', False, dict)
    return [DefaultInfo(executable = script, runfiles = _runfiles(ctx, dict))]

_APP_DESIGN_ATTRS = dict(
    _SCRIPT_PATCHED_ARXML_ATTRS,
    task_name = attr.string(default = "AppDesign")
)

app_design_dbg_script = rule(
    attrs = _APP_DESIGN_ATTRS | _ENV_FLAG_ATTR,
    implementation = _app_design_dbg_script_impl,
    toolchains = [":toolchain_type"]
)

def _app_design_impl(name, code, script_classes, task_name, file_args, pai_version, allow_beta, **kwargs):
    script_jar_name = name + "_script_jar"
    script_jar(
        name = script_jar_name,
        script_classes = script_classes,
        runtime_deps = code,
        pai_version = pai_version,
        allow_beta = allow_beta
    )
    script_task_name = name + "_script_task"
    script_task(
        name = script_task_name,
        script = script_jar_name,
        task_name = task_name,
        file_args = file_args
    )
    tasks = [script_task_name]
    script_patched_arxml(
        name = name,
        tasks = tasks,
        **kwargs
    )
    dbg_script_name = name + _DBG_SCRIPT_NAME_POSTFIX
    app_design_dbg_script(
        name = dbg_script_name,
        tasks = tasks,
        task_name = task_name,
        srcs = kwargs["srcs"],
        tags = ["no-ide"]
    )
    sh_binary(
        name = name + "_dbg",
        srcs = [dbg_script_name],
        use_bash_launcher = True,
        tags = ["dvcfg-dev"]
    )

app_design = macro(
    doc = "Internal macro for setting up an AppDesign project.",
    inherit_attrs = script_patched_arxml,
    attrs = dict(_APP_DESIGN_ATTRS,
        tasks = None,
        code = JAVA_LIBRARY_ATTRS["runtime_deps"],
        script_classes = attr.string_list(default = ["AppDesign"], configurable = False),
        pai_version = attr.string(mandatory = True, configurable = False),
        file_args = attr.string_keyed_label_dict(doc = "Optional file arguments (keys are arg names).", allow_files = True),
        allow_beta = attr.bool(doc = "Whether to allow usage of beta PAI APIs.", configurable = False)
    ),
    implementation = _app_design_impl
)

def _derive_ecuc_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".arxml")
    dict = { "dvcfg": ctx.toolchains[":toolchain_type"].cfg6.cli, _bsw_pkg: ctx.attr.bsw_pkg, "out": out.path, "srcs": ctx.attr.srcs }
    cmd = "{dvcfg} derive-ecuc run {-b} "
    if ctx.attr.settings:
        cmd += "{-c} "
        dict = dict | { "-c": ctx.attr.settings }
    return [_run_shell(ctx, out, cmd + "-o '{out}' {srcs}", dict, _exclusive_label(ctx))]

derive_ecuc = rule(
    doc = "Derive an ECU configuration from the given input files.",
    attrs = _BSW_PKG_ATTR | _ENV_FLAG_ATTR | {
        "settings": attr.label(doc = "Optional configuration file.", allow_single_file = [".json"]),
        "srcs": attr.label_list(doc = "Input files (ECU extract and - for post-build selectable only - EvaluatedVariantSet).", allow_files = [".arxml"], allow_empty = False)
    },
    implementation = _derive_ecuc_impl,
    toolchains = [":toolchain_type"]
)

def _expand_file_paths_impl(ctx):
    t = ctx.file.template
    out = ctx.actions.declare_file(ctx.label.name + (t.extension if t.extension and len(t.extension) < len(t.basename) - 1 else ""))
    ctx.actions.expand_template(
        t,
        out,
        substitutions = { k: single_file_from_target(v).path.replace("\\", "/") for k, v in ctx.attr.substitutions.items() }
    )
    return [DefaultInfo(files = depset([out]))]

expand_file_paths = rule(
    doc = "Expand file paths in a template.",
    attrs = {
        "template": attr.label(doc = "The UTF-8 encoded template file.", allow_single_file = True),
        "substitutions": attr.string_keyed_label_dict(doc = "Files whose paths to expand in the template.", allow_files = True)
    },
    implementation = _expand_file_paths_impl,
)

def _expand_location(ctx, target, build):
    return ctx.expand_location("$({} {})".format("locations" if build else "rlocationpaths", target.label), [target]).split(" ")

def _to_paths(ctx, target, build):
    if BuildSettingInfo in target:
        v = target[BuildSettingInfo].value
        return v if type(v) == _LIST_TYPE else [str(v)]
    paths = [p for t in target for p in _expand_location(ctx, t, build)] if type(target) == _LIST_TYPE else _expand_location(ctx, target, build)
    result = []
    tmp = ""
    for s in paths:
        p = tmp + " " + s if tmp else s
        if p.startswith("'"):
            if p.endswith("'") and not p.endswith("\\'"):
                result.append(p if build else "$(rlocation {})".format(p))
                tmp = ""
            else:
                tmp = p
        else:
            result.append(p if build else "$(rlocation {})".format(p))
    return result

def _bsw_pkg(ctx, target, build):
    paths = _to_paths(ctx, target, build)
    if len(paths) == 1:
        return "-b", "-b " + paths[0]
    for p in paths:
        i = p.find("/Components/")
        if i != -1:
            return "-b", "-b " + ((p[:i] + ("'" if p.startswith("'") else "")) if build else '"$(r={}; echo "${{r%%/Components/*}}")"'.format(p))
    fail("The BSW package must either be provided as folder or as a label aggregating all BSW package files relevant for DaVinci Configurator Classic Version 6.")

_SPECIAL_KEYS = {
    _bsw_pkg: "-b"
}

def _item(ctx, item, build):
    k, v = item
    if type(v) == _PRIMITIVE_TYPE:
        return item
    if k in _SPECIAL_KEYS:
        return k(ctx, v, build)
    if k.startswith("-"):
        return k, k + " " + (" " + k + " ").join(_to_paths(ctx, v, build))
    key_and_sep = k.split("|")
    if len(key_and_sep) != 2:
        key_and_sep = [k, " "]
    return key_and_sep[0], key_and_sep[1].join(_to_paths(ctx, v, build))

def _format_dict(ctx, dict, build):
    return { k: v for k, v in [_item(ctx, i, build) for i in dict.items()] }

def _files(target):
    return [f for t in target for f in t[DefaultInfo].files.to_list()] if type(target) == _LIST_TYPE else target[DefaultInfo].files.to_list()

def _input_files(dict):
    return [f for v in dict.values() if type(v) != _PRIMITIVE_TYPE for f in _files(v)]

_PREPARE_FOLDER = "rm -rf '{_parent_dir_}'\nmkdir -p '{project_dir}'\n"
_UNTAR = "tar --force-local -zxf {_upstream_} -C '{project_dir}'\n"
_COMMON_TAR_OPTS = "--force-local --exclude '*.~lock' --exclude 'dvcfg.local.properties' --exclude 'BUILD' --exclude 'BUILD.bazel' --exclude '.gitignore'"
_TAR = "\ntar " + _COMMON_TAR_OPTS + " -zcf '{_parent_dir_}/dvproject.tar.gz' -C '{project_dir}' .\nrm -rf '{project_dir}'"
_STOP = '\n{dvcfg} stop {-p} --force'

def _from_scratch_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + "/dvproject.tar.gz")
    cfg6 = ctx.toolchains[":toolchain_type"].cfg6
    cmd = _PREPARE_FOLDER + "{dvcfg} project create {-b} --project-name '{name}' -o '{project_dir}'"
    name = ctx.attr.project_name or ctx.label.package[ctx.label.package.rfind("/") + 1:] or ctx.label.name
    dict = { "_parent_dir_": out.dirname, "project_dir": out.dirname + "/_", "dvcfg": cfg6.cli, _bsw_pkg: ctx.attr.bsw_pkg, "name": name }
    patcher_tool = None
    if ctx.attr.settings:
        cmd += "\n'{patcher}' '{project_dir}/{name}.dvjson' {settings}"
        dict = dict | { "patcher": cfg6.settings_patcher.executable.path, "settings": ctx.attr.settings }
        patcher_tool = [cfg6.settings_patcher]
    return [_run_shell(ctx, out, cmd + _TAR, dict, _exclusive_label(ctx), ctx.label.name + "/script.sh", patcher_tool), DvProjectProvider(dvjson = name + ".dvjson", bsw_pkg = ctx.attr.bsw_pkg)]

from_scratch = rule(
    doc = "Create a new DaVinci Configurator Classic Version 6 project.",
    attrs = _BSW_PKG_ATTR | _ENV_FLAG_ATTR | {
        "project_name": attr.string(doc = "Optional name for the DaVinci project (e.g. used as .dvjson file name). Defaults to last segment of this target's package name or (for targets in the root package) to this target's name."),
        "settings": attr.label(doc = """Optional JSON file for overriding default project settings.
E.g., for setting `allowMergeConflicts` in the `General.json` file to `true` and removing the mapping for the `Dcm` module from the `moduleDefinitionMappings` array in the `Ifp.json` file:

```json
{
  "general": {
    "allowMergeConflicts": true
  },
  "ifp": {
    "moduleDefinitionMappings": [
      { "__delete__": true, "moduleConfigName": "Dcm" }
    ]
  }
}
```

Each object-typed property is merged into the settings file referenced by the .dvjson file with the corresponding key:

- Object-typed properties are merged recursively.
- Primitive-typed properties are overwritten with the given value (use `null` to delete the property).
- Arrays with primitive-typed elements are merged as duplicate-free unions.
- Objects in arrays are identified by a key property:
  - In `General.json`, `useCases` are identified by their `vector` property.
  - In `Ifp.json`, `moduleDefinitionMappings` are identified by their `moduleConfigName` (see example) and `comControllerMappings` by their `clusterPath`.
  - Use the `__delete__` property (see example) to remove an object from the array.

Some settings might point to generated files. Use [expand_file_paths](#expand_file_paths) for these.""", allow_single_file = [".json"])
    },
    implementation = _from_scratch_impl,
    toolchains = [":toolchain_type"]
)

def _hybrid_impl(ctx):
    dvjson_target = [t for t in ctx.attr.srcs if [f for f in t[DefaultInfo].files.to_list() if f.extension == "dvjson"]]
    if len(dvjson_target) != 1:
        fail("Expected a single .dvjson file in srcs.")
    dvjson_target = dvjson_target[0]
    if dvjson_target.label.repo_name:
        fail("The .dvjson file must reside in the workspace.")
    dvjson_file = [f for f in dvjson_target[DefaultInfo].files.to_list() if f.extension == "dvjson"]
    if len(dvjson_file) != 1:
        fail("Expected a single .dvjson file in srcs.")
    dvjson_file = dvjson_file[0]
    if not dvjson_file.is_source:
        fail("The .dvjson files must be a source file and no generated target.")
    prefix = dvjson_file.dirname + "/"
    if [f for f in ctx.files.srcs if not f.path.startswith(prefix)]:
        fail("All srcs must be contained below the folder containing the .dvjson file.")
    out = ctx.actions.declare_file(ctx.label.name + "/dvproject.tar.gz")
    exclude = (" --exclude '" + "' --exclude '".join(ctx.attr.derived) + "'") if ctx.attr.derived else ""
    p = DvProjectProvider(
        dvjson = dvjson_file.basename,
        bsw_pkg = ctx.attr.bsw_pkg,
        hybrid = dvjson_file.dirname,
        copy_hybrid = "tar " + _COMMON_TAR_OPTS + exclude + " -hcf - -C '" + dvjson_file.dirname + "' . | tar --force-local -xf - -C '{project_dir}'"
    )
    return [_run_shell(ctx, out, _PREPARE_FOLDER + p.copy_hybrid + _TAR, { "_parent_dir_": out.dirname, "project_dir": out.dirname + "/_", "_": ctx.attr.srcs }, None, ctx.label.name + "/script.sh"), p]

hybrid = rule(
    doc = "Use an existing DaVinci Configurator Classic Version 6 project.",
    attrs = _BSW_PKG_ATTR | _ENV_FLAG_ATTR | {
        "srcs": attr.label_list(doc = """The files of a checked-in project that invalidate this target when they change:

- The .dvjson file (always required).
- All settings .json files (referenced by the .dvjson file).

All of these files must be contained below the parent folder of the .dvjson file.

Usually a `hybrid` target is extended using [apply_command](#apply_command).
All checked-in project files must be listed as inputs of the `apply_command` target that needs to re-run when they change.

Typically, it is the `project update` command that needs to be re-executed when any files in the `./Config` folder have been modified:

```starlark
apply_command(
    name = "project",
    project = ":upstream",
    command = '{dvcfg} project update {-p} {-b}',
    # changes in any file inside the ./Config folder invalidate this target
    # instable ReferenceCorrectionData.arxml is excluded
    inputs = { "user_ecuc": glob(include = ["Config/**"], exclude = ["Config/StructuredExtract/BswConfig/ReferenceCorrectionData.arxml"]) }
)
```

Modifications to the files invalidate the target even if they are not used in the actual CLI call.""", allow_files = True),
        "derived": attr.string_list(doc = "Optional GNU tar exclude patterns listing all derived project files/folders.", default = ["./Output"])
    },
    implementation = _hybrid_impl
)

def _check_keys(built_in, user):
    reserved = [_SPECIAL_KEYS.get(k) if k in _SPECIAL_KEYS else k.split("|")[0] for k in built_in]
    clashes = [k for k in user.keys() if k.split("|")[0] in reserved]
    clashes and fail("The following keys are reserved for internal purposes: {}. Please choose different ones.".format(", ".join(clashes)))
    return built_in | user

_COMMAND_ATTRS = {
    "command": attr.string(doc = """Command to run on the project (see [run_shell](https://bazel.build/rules/lib/builtins/actions#run_shell)).
Separate multiple CLI calls with newline or semicolon.""", mandatory = True),
    "inputs": attr.string_keyed_label_dict(doc = """Inputs used in `command`. The following rules apply:

- Dictionary keys starting with `-` (minus): `inputs = { "-f": "<label>" }` and `command = "... {-f} ..."` yield a resulting command line like this: `... -f <file1> -f <file2> ...` (i.e., all files are listed with the preceeding switch).
- Dictionary keys containing `|` (pipe): `inputs = { "files|,": "<label>" }` and `command = "... -f {files} ..."` yield a resulting command line like this: `... -f <file1>,<file2> ...` (i.e, all files are listed, joined by the given separator).
- Pipe and separator are optional defaulting to a single space separator, i.e.: `inputs = { "files": "<label>" }` and `command = "import {files}"` yield a resulting command line like this: `import <file1> <file2> ...`.""", allow_files = True)
}

def _next_token_and_rest(s):
    rest = s.lstrip()
    if s.find("\n", 0, len(s) - len(rest)) != -1:
        return "", s
    s = rest
    if s.startswith('"') or s.startswith("'"):
        segments = s[1:].split(s[0])
        for i, seg in enumerate(segments):
            if not seg.endswith("\\"):
                return s[0] + s[0].join(segments[:i + 1]) + s[0], s[0].join(segments[i + 1:])
    for i in range(len(s)):
        if (s[i].isspace() or s[i] == ";") and (i == 0 or s[i - 1] != "\\"):
            return s[:i], s[i:]
    return s, ""

def _is_cmd(s, *cmds):
    for c in cmds:
        token, s = _next_token_and_rest(s)
        if token != c:
            return False
    return True

def _fixup_eac_arg(c, is_hybrid, dict):
    if _is_cmd(c, "eac"):
        if is_hybrid:
            c = c.replace("eac", "eac --hybrid", 1)
        i = c.find("//")
        if i != -1:
            arg = c[i + 2:]
            for k in dict.keys():
                k = _SPECIAL_KEYS.get(k, k)
                arg = arg.replace("{{" + k + "}}", "{" + k + "}")
            return c[:i + 2] + arg
    return c

def _join_dvcfg_cmds(p, commands, dict):
    result = ""
    differ_used = False
    for cmd_index, cmd in enumerate(commands):
        diff_cmds = cmd.split("{diff}")
        dvcfg_prefix = "" if cmd_index == 0 else "{dvcfg}"
        if len(diff_cmds) == 1:
            result = result + dvcfg_prefix + cmd
            continue
        differ_used = True
        diff_with_predecessor = False
        dvcfg_cmd = diff_cmds[0]
        for diff_cmd in diff_cmds[1:]:
            jsonl, rest = _next_token_and_rest(diff_cmd)
            if not jsonl:
                fail("Expected a project folder relative path to the JSONL output file as first argument for the diff command.")
            theirs, rest = _next_token_and_rest(rest)
            if theirs:
                if not (theirs.startswith("{") and theirs.endswith("}")):
                    fail("Expected notation like {theirs} for the other project of the diff command.")
                theirs = theirs[1:len(theirs) - 1]
                if not dict.get(theirs):
                    fail("Expected " + theirs + " (used as theirs for the diff command) to be present in the rule's inputs.")
                dvcfg_cmd = dvcfg_cmd + "mkdir -p '{_parent_dir_}/___'\n"\
                    + _UNTAR.replace("_upstream_", theirs).replace("{project_dir}", "{_parent_dir_}/___")\
                    + "{dvcfg} automation run {-b} {-p} --no-save -l {rules_cfg6_differ} -t diff -a diff -a '\"-t=../___/" + dict.get(theirs)[DvProjectProvider].dvjson + jsonl + "\"'\nrm -rf '{_parent_dir_}/___'"\
                    + rest
            elif diff_with_predecessor:
                fail("Supporting one diff per CLI call, only.")
            else:
                diff_with_predecessor = True
                dvcfg_cmd = "mkdir -p '{_parent_dir_}/__'\n"\
                    + "cp -r '{project_dir}/.' '{_parent_dir_}/__/' || true\n"\
                    + dvcfg_prefix + dvcfg_cmd\
                    + "{dvcfg} automation run {-b} {-p} --no-save -l {rules_cfg6_differ} -t diff -a diff -a '\"-t=../__/" + p.dvjson + jsonl + "\"'\nrm -rf '{_parent_dir_}/__'"\
                    + rest
        result = result + ("" if diff_with_predecessor else dvcfg_prefix) + dvcfg_cmd
    return result, differ_used

def _internal_apply_command_impl(ctx):
    p = ctx.attr.project[DvProjectProvider]
    out = ctx.actions.declare_file(ctx.label.name + "/dvproject.tar.gz")
    dict = _check_keys(
        {
            "_upstream_": ctx.attr.project,
            "_parent_dir_": out.dirname,
            "project_dir": out.dirname + "/_",
            "dvcfg": ctx.toolchains[":toolchain_type"].cfg6.cli,
            _bsw_pkg: p.bsw_pkg,
            "-p": "-p '" + out.dirname + "/_/" + p.dvjson + "'"
        },
        ctx.attr.inputs
    )
    is_hybrid = hasattr(p, "hybrid")
    dvcfg_commands = [_fixup_eac_arg(c, is_hybrid, dict) for c in ctx.attr.command.split("{dvcfg}")]
    hybrid = (p.copy_hybrid + "\n") if (is_hybrid and [c for c in dvcfg_commands if _is_cmd(c, "project", "update")]) else ""
    cmd, differ_used = _join_dvcfg_cmds(p, dvcfg_commands, dict)
    if differ_used:
        dict = dict | { "rules_cfg6_differ": ctx.toolchains[":toolchain_type"].cfg6.differ }
    return [_run_shell(ctx, out, _PREPARE_FOLDER + _UNTAR + hybrid + cmd + _STOP + _TAR, dict, ctx.attr.env, ctx.label.name + "/script.sh"), p]

_ENV_ATTR = { "env": attr.string_dict(doc = """Optional environment variables for this command.

To specify "DaVinci-Configurator-6-only" environment variables for individual calls use the repeatable flag `--@rules_cfg6//:env=KEY=VALUE` on the command line:

```
bazel run //my:target --@rules_cfg6//:env=DVCFG_CACHE_DISABLED=true
```

Use `--@rules_cfg6//:env` in `.bazelrc` to specify environment variables for all DaVinci Configurator 6 calls:

```
build:linux --@rules_cfg6//:env=DVCFG_JVM_ARGS="-Djavax.net.ssl.trustStore=/etc/ssl/certs/java/cacerts -Xss2m"
```
""") }

internal_apply_command = rule(
    attrs = _ENV_ATTR | _ENV_FLAG_ATTR | _COMMAND_ATTRS | { "project": attr.label(doc = "The project to which to apply the command.", allow_single_file = True, providers = [DvProjectProvider], mandatory = True) },
    implementation = _internal_apply_command_impl,
    toolchains = [":toolchain_type"]
)

def _apply_command_impl(name, dev_target, **kwargs):
    internal_apply_command(name = name, **kwargs)
    if dev_target:
        run_command(name = name + "_dev", **kwargs)

apply_command = macro(
    doc = """Extend a project by running a command on it (see [here](https://help.vector.com/davinci-configurator-classic/en/latest/user-manual/references/cli/index.html) for available commnds). E.g.:

- `{dvcfg} project update {-b} {-p}` updates the project (e.g. on input file changes).
- `{dvcfg} project validate {-b} {-p} --fail-on NONE` creates a validation report. [project_file](#project_file) with `path = "Output/Log/ValidationOutput.json"` yields the report.
- `{dvcfg} project generate {-b} {-p}` generates BSW code. [project_folder](#project_folder) with `path = "Output/Source/GenData"` yields the generation result.
- `{dvcfg} project generate-swct {-b} {-p}` generates SWC templates. [project_folder](#project_folder) with `path = "Output/Source/Templates"` yields the generation result.
- `{dvcfg} automation run {-b} {-p} {-l} -t MyTask` runs a PAI task (see `inputs` on how to provide the script location `{-l}`).
- `{dvcfg} export run {-b} {-p} -o "{project_dir}" -e everything` exports the entire AUTOSAR model. [project_file](#project_file) with `path = "Exported_everything.arxml"` yields the result.

`{dvcfg}` is expanded to the path of the DaVinci Configurator 6 CLI executable.
Use `{-p}` for the project and `{-b}` for the BSW package.
`{project_dir}` is expanded to the project folder (unquoted; useful for specifying output locations).

The `{diff}` command can be used to compare the states of a project before and after a command has been applied. E.g., a command like

```
{dvcfg} eac {-b} {-p} ...
{diff} eac.jsonl

{dvcfg} project update {-b} {-p}
{diff} update.jsonl
```

applies EaC and then updates the project. Additionally two JSONL files are created inside the project:

- `eac.jsonl` contains the comparison of the project before and after EaC has been applied.
- `update.jsonl` contains the comparison of the project after EaC has been applied and after the project has been updated.

The `{diff}` command can also be used with a second argument:

```
{diff} diff.jsonl {theirs}
```

If used like this, `input` is expected to contain an entry like `{ "theirs": ":some_project" }` where `:some_project`
is a target pointing to another DaVinci project.

Use [project_file](#project_file) with the same path as has been procided to `{diff}` to extract the created JSONL reports.
""",
    inherit_attrs = internal_apply_command,
    attrs = { "dev_target": attr.bool(doc = "Setting this to `True` results in a convenience development target `<name>_dev` for manually running/debugging the command.", configurable = False) },
    implementation = _apply_command_impl
)

def _run_command_script_impl(ctx):
    cmd = ctx.attr.command
    dict = {
        "_parent_dir_": ctx.label.name,
        "project_dir": ctx.label.name + "/_",
        "dvcfg": ctx.toolchains[":toolchain_type"].cfg6.cli,
    }
    is_hybrid = False
    p = None
    if ctx.attr.project:
        p = ctx.attr.project[DvProjectProvider]
        dvjson = ctx.label.name + "/_/" + p.dvjson
        if hasattr(p, "hybrid"):
            is_hybrid = True
            hybrid_dir = "$BUILD_WORKSPACE_DIRECTORY/{}".format(p.hybrid)
            dvjson = hybrid_dir + "/" + p.dvjson
            dict = dict | { "hybrid_dir": hybrid_dir }
            cmd = 'cp -r "{project_dir}/." "{hybrid_dir}"\n' + cmd.replace("{project_dir}", "{hybrid_dir}")
        dict = dict | { "_upstream_": ctx.attr.project, _bsw_pkg: p.bsw_pkg, "-p": '-p "{}"'.format(dvjson) }
    dict = _check_keys(dict, ctx.attr.inputs)
    cmd, differ_used = _join_dvcfg_cmds(p, [_fixup_eac_arg(c, is_hybrid, dict) for c in cmd.split("{dvcfg}")], dict)
    if differ_used:
        differ = ctx.toolchains[":toolchain_type"].cfg6.differ
        dict = dict | { "rules_cfg6_differ": differ }
        runfiles = _runfiles(ctx, dict).merge(differ[DefaultInfo].default_runfiles)
    else:
        runfiles = _runfiles(ctx, dict)
    cmd = 'export DVCFG_BUILD_SYSTEM_PATH="$BUILD_WORKSPACE_DIRECTORY/{}"\n'.format(ctx.label.package) + cmd
    if p:
        cmd = _PREPARE_FOLDER + _UNTAR + cmd
    script = _script(ctx, ctx.label.name + "/script.sh", _export_env(ctx) + cmd, False, dict)
    return [DefaultInfo(executable = script, runfiles = runfiles)]

run_command_script = rule(
    attrs = _COMMAND_ATTRS | _ENV_FLAG_ATTR | { "project": attr.label(doc = "The project on which to run the command. Only required if the command needs a project.", allow_single_file = True, providers = [DvProjectProvider]) },
    implementation = _run_command_script_impl,
    toolchains = [":toolchain_type"]
)

def _run_command_impl(name, project, command, inputs, tags, **kwargs):
    script_name = name + "_script"
    run_command_script(
        name = script_name,
        project = project,
        command = command,
        inputs = inputs,
        tags = ["no-ide"]
    )
    sh_binary(
        name = name,
        srcs = [script_name],
        use_bash_launcher = True,
        tags = tags + ["dvcfg-dev"],
        **kwargs
    )

run_command = macro(
    doc = """Run a command on a project (see [here](https://help.vector.com/davinci-configurator-classic/en/latest/user-manual/references/cli/index.html) for available commnds).
See [apply_command](#apply_command) for some examples.
When running on an hybrid project, the resulting project is written back to the workspace.
Use `$BUILD_WORKSPACE_DIRECTORY` to specify locations relative to the workspace.""",
    inherit_attrs = run_command_script,
    attrs = _ENV_ATTR | { "tags": attr.string_list(configurable = False) },
    implementation = _run_command_impl
)

_NO_DEFAULT_CONTENT = "\0"

def _project_file_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.out or ctx.label.name)
    path = ctx.attr.path.replace("\\", "/")
    if not path.startswith("./"):
        path = "./" + path
    cmd = "{{ tar --force-local -xzOf '{}' '{}'" + ("" if ctx.attr.default_content == _NO_DEFAULT_CONTENT else ' || printf \'%s\' "{}" '.format(ctx.attr.default_content.replace('"', '\\"'))) + "; }} > '{}'"
    ctx.actions.run_shell(outputs = [out], inputs = [ctx.file.project], command = cmd.format(ctx.file.project.path, path, out.path))
    return [DefaultInfo(files = depset([out]))]

project_file = rule(
    doc = "Get a file from a project.",
    attrs = {
        "project": attr.label(doc = "The project from which to get the file.", allow_single_file = True, mandatory = True),
        "path": attr.string(doc = "The path of the file relative to the project folder.", mandatory = True),
        "out": attr.string(doc = "Optional name for the created file (defaults to label name)."),
        "default_content": attr.string(doc = "Optional default content to return in case the project does not contain a file at the given path. Omit this to let the action fail in case the file is missing.", default = _NO_DEFAULT_CONTENT)
    },
    implementation = _project_file_impl
)

def _project_folder_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    path = ctx.attr.path.replace("\\", "/")
    if path and not path.startswith("./"):
        path = "./" + path
    cmd = "tar --force-local -xzf '{}' -C '{}' --strip-components {} '{}'".format(ctx.file.project.path, out.path, path.count("/") + 1, path)
    ctx.actions.run_shell(outputs = [out], inputs = [ctx.file.project], command = cmd)
    return [DefaultInfo(files = depset([out]))]

project_folder = rule(
    doc = "Get a folder from a project.",
    attrs = {
        "project": attr.label(doc = "The project from which to get the folder.", allow_single_file = True, mandatory = True),
        "path": attr.string(doc = "The path of the folder relative to the project folder.")
    },
    implementation = _project_folder_impl
)

def _list_project_files_script_impl(ctx):
    dict = { "project": ctx.attr.project }
    script = _script(ctx, ctx.label.name + ".sh", "tar --force-local -tzf {project} | sed -e '/\\/$/d' -e 's|^\\./||'", False, dict)
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles(files = _input_files(dict)))]

list_project_files_script = rule(
    attrs = { "project": attr.label(doc = "The project whose files to list.", allow_single_file = True, mandatory = True) },
    implementation = _list_project_files_script_impl
)

def _list_project_files_impl(name, project, **kwargs):
    script_name = name + "_script"
    list_project_files_script(
        name = script_name,
        project = project
    )
    sh_binary(
        name = name,
        srcs = [script_name],
        use_bash_launcher = True,
        **kwargs
    )

list_project_files = macro(
    doc = "List all files contained in a project (paths relative to the project folder, usable as `path` in [project_file](#project_file)). Run with `bazel run`.",
    inherit_attrs = list_project_files_script,
    implementation = _list_project_files_impl
)

_COPY = """_copy() {{
  local dst="$2"
  if [[ "$dst" == */ ]]; then
    dst="$dst$(basename "$1")"
  fi
  if [[ -d "$1" ]]; then
    mkdir -p "$dst"
    cp -R "$1/." "$dst"
  else
    mkdir -p "$(dirname "$dst")"
    cp "$1" "$dst"
  fi
}}"""

def _copy_files_script_impl(ctx):
    cmd = _COPY
    for name, value in ctx.attr.env.items():
        cmd += '\n{}="{}"'.format(name, value.replace('"', '\\"'))
    dict = {}
    i = 0
    for target, dst in ctx.attr.from_to.items():
        dst = dst.replace("\\", "/")
        if not dst.endswith("/") and len(target[DefaultInfo].files.to_list()) != 1:
            fail("Expected exactly one file/folder from {} for destination '{}' but got {} (use a trailing '/' to copy into a folder).".format(target.label, dst, len(target[DefaultInfo].files.to_list())))
        source = "src_" + str(i)
        i += 1
        dict.update([(source, target)])
        cmd += '\n_copy {{{}}} {}'.format(source, ("'{}'" if _is_absolute(dst) else '"$BUILD_WORKSPACE_DIRECTORY/{}"').format(dst))
    script = _script(ctx, ctx.label.name + ".sh", cmd, False, dict)
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles(files = _input_files(dict)))]

copy_files_script = rule(
    attrs = {
        "from_to": attr.label_keyed_string_dict(doc = """Files/folders to copy (label -> destination). E.g.:

```starlark
files = {
    ":file": "destination/file.txt",        # file -> to given path
    ":file": "destination/",                # file -> into given folder
    ":folder": "destination/",              # folder -> into given folder (yields gen/<folder name>)
    ":folder": "destination",               # folder -> to given path
}
```

- A destination ending with `/` denotes a folder to copy into, otherwise the path of the file/folder to create (requires the label to provide a single file/folder).
- Relative destinations are resolved relative to the workspace root.
- Existing destination files are overwritten, existing destination folders are merged.""", allow_files = True, allow_empty = False, mandatory = True),
        "env": attr.string_dict(doc = "Optional environment variables.")
    },
    implementation = _copy_files_script_impl
)

def _copy_files_impl(name, from_to, env, **kwargs):
    script_name = name + "_script"
    copy_files_script(
        name = script_name,
        from_to = from_to,
        env = env,
        tags = ["no-ide"]
    )
    sh_binary(
        name = name,
        srcs = [script_name],
        use_bash_launcher = True,
        **kwargs
    )

copy_files = macro(
    doc = "Copy files/folders (e.g. build results) to the workspace or any other location.",
    inherit_attrs = copy_files_script,
    implementation = _copy_files_impl
)

def _open_impl(evo1, **kwargs):
    run_command(command = ("'" + evo1 + "'" if evo1 else "{dvcfg} project start") + """ {-b} {-p}
echo 'Project has been opened in DaVinci Configurator Classic Version 6.'
echo 'Terminate this run to shut down DaVinci Configurator Classic Version 6.'
read -n 1 -s -r -p 'Press any key to terminate...'""" + _STOP, **kwargs)

open = macro(
    doc = "Open a project in DaVinci Configurator Classic Version 6.",
    attrs = {
        "project": attr.label(doc = "The project to open.", allow_single_file = True, mandatory = True),
        "evo1": attr.string(doc = "Optional absolute path to a DaVinci Configurator Classic Version 6 Evo1 GUI launcher.", configurable = False)
    },
    implementation = _open_impl
)
