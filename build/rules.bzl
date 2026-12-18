load("@bazel_skylib//rules:expand_template.bzl", "expand_template")
load("@rules_pkg//pkg/private/zip:zip.bzl", "pkg_zip")
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")
load("@stardoc//stardoc:stardoc.bzl", "stardoc")

_STARDOC_HEADER = "<!-- Generated with Stardoc: http://skydoc.bazel.build -->"

def _expand_target(ctx, target):
    return "$(rlocation {})".format(ctx.expand_location("$(rlocationpath {})".format(target.label), [target]))

def _build_module_script_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        output = out,
        is_executable = True,
        content = """
if [ ! -d "{folder}" ]; then
  mkdir -p "{folder}"
  cp "{module_bazel}" "{source_json}" "{readme}" "{folder}"
fi
""".format(
            folder = "$BUILD_WORKSPACE_DIRECTORY/modules/" + ctx.attr.module_name + "/" + ctx.attr.version,
            module_bazel = _expand_target(ctx, ctx.attr.module_bazel),
            source_json = _expand_target(ctx, ctx.attr.source_json),
            readme = _expand_target(ctx, ctx.attr.readme)
        )
    )
    return [DefaultInfo(executable = out, runfiles = ctx.runfiles(files = [ctx.file.module_bazel, ctx.file.source_json, ctx.file.readme]))]

build_module_script = rule(
    attrs = {
        "module_bazel": attr.label(allow_single_file = ["MODULE.bazel"], mandatory = True),
        "source_json": attr.label(allow_single_file = ["source.json"], mandatory = True),
        "readme": attr.label(allow_single_file = ["README.md"], mandatory = True),
        "module_name": attr.string(mandatory = True),
        "version": attr.string(mandatory = True)
    },
    implementation = _build_module_script_impl
)

def _build_module_impl(name, version, **kwargs):
    stardoc_name = name + "_stardoc"
    stardoc(
        name = stardoc_name,
        input = "@{}//:defs.bzl".format(name),
        out = name + "/stardoc.md",
        deps = ["@{}//:rules".format(name)]
    )
    readme_name = name + "_readme"
    expand_template(
        name = readme_name,
        template = stardoc_name,
        out = name + "/README.md",
        substitutions = {
            _STARDOC_HEADER: """{header}

# {name} v{version}

```starlark
bazep_dep(name = "{name}", version = "{version}")
```""".format(header = _STARDOC_HEADER, name = name, version = version)
        }
    )
    module_bazel_label = Label("@{}//:MODULE.bazel".format(name))
    module_bazel_name = name + "_module_bazel"
    expand_template(
        name = module_bazel_name,
        template = module_bazel_label,
        out = name + "/MODULE.bazel",
        substitutions = { 'module(name = "' + name: 'module(name = "{}", version = "{}'.format(name, version) }
    )
    build_bazel_name = name + "_build_bazel"
    expand_template(
        name = build_bazel_name,
        template = module_bazel_label.same_package_label("BUILD.bazel"),
        out = name + "/BUILD.bazel",
        substitutions = { '\nfilegroup(name = "srcs", srcs = glob(include = ["**"], exclude = ["BUILD.bazel"]))': '' }
    )
    pkg_zip_name = name + "_pkg_zip"
    zip_name = name + "/{}-{}.zip".format(name, version)
    pkg_zip(
        name = pkg_zip_name,
        srcs = [module_bazel_label.same_package_label("srcs"), build_bazel_name],
        out = zip_name
    )
    source_json_name = name + "_source_json"
    native.genrule(
        name = source_json_name,
        srcs = [pkg_zip_name],
        outs = [name + "/source.json"],
        cmd = """
release_tag=$$(curl -s https://api.github.com/repos/vectorgrp/bazel-registry/tags | grep '"name":' | head -1 | sed 's/.*": "\\([^"]*\\)",/\\1/')
sha256=$$(openssl dgst -sha256 -binary "$<" | openssl base64 -A)
printf '{"url":"https://github.com/vectorgrp/bazel-regristry/releases/download/%s/""" + zip_name + '","integrity":"sha256-%s"}\' $$release_tag $$sha256 > "$@"',
        tags = ["no-ide"]
    )
    build_module_script_name = name + "_build_module"
    build_module_script(
        name = build_module_script_name,
        module_bazel = module_bazel_name,
        source_json = source_json_name,
        readme = readme_name,
        module_name = name,
        version = version,
        tags = ["no-ide"]
    )
    sh_binary(
        name = name + "_build",
        srcs = [build_module_script_name],
        use_bash_launcher = True,
        **kwargs
    )

build_module = macro(
    attrs = { "version": attr.string(doc = "The version to release the module as.", mandatory = True, configurable = False) },
    implementation = _build_module_impl
)

def _build_all_modules_script_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        output = out,
        is_executable = True,
        content = """set -eo pipefail
cd "$BUILD_WORKSPACE_DIRECTORY"
bazel mod graph --depth=2 | sed -e 's/[[:space:]]*$//' -e '/^$/d' > build/dependencies.txt
if ! git diff --exit-code -- build/dependencies.txt; then
    echo "ERROR: The module graph changed. Review build/dependencies.txt and commit it, then run again." >&2
    exit 1
fi
""" + "".join(['source "{}"\n'.format(_expand_target(ctx, s)) for s in ctx.attr.scripts])
    )
    return [DefaultInfo(
        executable = out,
        runfiles = ctx.runfiles(files = ctx.files.scripts).merge_all([s[DefaultInfo].default_runfiles for s in ctx.attr.scripts])
    )]

build_all_modules_script = rule(
    attrs = { "scripts": attr.label_list(doc = "The build_module_script targets to call.", providers = [DefaultInfo]) },
    implementation = _build_all_modules_script_impl
)

def build_all_modules(name):
    script_name = name + "_script"
    build_all_modules_script(
        name = script_name,
        scripts = [k for k, v in native.existing_rules().items() if v["kind"] == "build_module_script"],
        tags = ["no-ide"]
    )
    sh_binary(
        name = name,
        srcs = [script_name],
        use_bash_launcher = True
    )
