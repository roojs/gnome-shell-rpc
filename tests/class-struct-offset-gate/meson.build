test(
  'class-struct-offset-gate',
  find_program('sh'),
  args: [
    files('check.sh'),
    meson.project_build_root() / 'src',
    mutter_typelib_dir,
    files('check.js'),
    client_lib_rpath,
  ],
  depends: [clutter_rpc_typelib, st_rpc_typelib],
)
