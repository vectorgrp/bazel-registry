"""Rule builder for dvcfg6 code generation rules."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//private:project_provider.bzl", "Cfg6ProjectInfo", "UPSTREAM_ATTR", "get_bsw_pkg_root", "get_project_root")
load("//toolchain:defs.bzl", "TOOLCHAIN_TYPE")
load(":remote_caching.bzl", "RemoteCacheInfo")

def cfg6_generation_rule(command_builder, attrs = {}, **kwargs):
    def _impl(ctx):
        # Generation involves two actions:
        # 1. Run DaVinci generate on the inputs project and sip with a single intermediate directory as output.
        #    Copy both inputs to a filesystem location where DaVinci is able to read-write in them.
        #    Also dereference symlinks along the way
        # 2. Copy the requested generated files out of the intermediate directory to the final location.
        #    This is split into a second action to prevent cache invalidations / reexecutions of DaVinci, when the set of requested generated files changes.
        intermediate_output_dir = ctx.actions.declare_directory(ctx.label.name + "/output")
        toolchain = ctx.toolchains[TOOLCHAIN_TYPE].cfg6
        project_in = ctx.attr.upstream[Cfg6ProjectInfo]

        project_in_root_dir = get_project_root(project_in)
        bsw_pkg_root_dir = get_bsw_pkg_root(project_in)

        command = command_builder(ctx)
        env = {
            "CFG6_DVCFG_EXE": toolchain.cli_exe.path,
            "CFG6_PROJECT_DIR": project_in_root_dir,
            "CFG6_BSW_PKG_DIR": bsw_pkg_root_dir,
            "CFG6_COMMAND": command.command,
            "CFG6_OUTPUT_DIR": intermediate_output_dir.path,
        }

        inputs = [project_in.project_files, project_in.bsw_pkg_files]
        if toolchain.files:
            inputs.append(toolchain.files)

        remote_cache_info = ctx.attr._remote_cache[RemoteCacheInfo]
        if remote_cache_info.enabled:
            # We need to provide the directory instead of the actual config file
            env["DVCFG_CACHE_CONFIG_LOCATION"] = remote_cache_info.config_file.path.rpartition("/")[0]
            inputs.append(depset([remote_cache_info.config_file]))

        if ctx.attr._extra_jvm_args:
            env["EXTRA_JVM_ARGS"] = ctx.attr._extra_jvm_args[BuildSettingInfo].value

        ctx.actions.run(
            executable = ctx.executable._generate_script,
            arguments = [command.args],
            env = env,
            inputs = depset(transitive = inputs),
            outputs = [intermediate_output_dir],
            toolchain = TOOLCHAIN_TYPE,
            mnemonic = "DaVinciCfg6",
        )

        # copy files out of intermediate_output_dir
        output_files = ctx.outputs.output_files
        if output_files:
            output_dir_path = "{}/{}/".format(ctx.genfiles_dir.path, ctx.label.package)
            for output_file in output_files:
                if not output_file.path.startswith(output_dir_path):
                    fail("{} not in expected directory {}".format(output_file, output_dir_path))
            ctx.actions.run(
                executable = ctx.executable._copy_script,
                arguments = [ctx.actions.args().add(intermediate_output_dir.path).add(output_dir_path)],
                inputs = [intermediate_output_dir],
                outputs = output_files,
            )
        return [
            DefaultInfo(
                files = depset([intermediate_output_dir]),
            ),
        ]

    return rule(
        implementation = _impl,
        attrs = dict(
            UPSTREAM_ATTR,
            output_files = attr.output_list(mandatory = False),
            _remote_cache = attr.label(providers = [RemoteCacheInfo], default = Label("//:remote_cache")),
            _extra_jvm_args = attr.label(providers = [BuildSettingInfo], default = Label("//:extra_jvm_args")),
            _generate_script = attr.label(default = Label("//private/wrappers:generate"), allow_single_file = True, executable = True, cfg = "exec"),
            _copy_script = attr.label(default = Label("//private/wrappers:copy"), allow_single_file = True, executable = True, cfg = "exec"),
            **attrs
        ),
        toolchains = [TOOLCHAIN_TYPE],
        **kwargs
    )
