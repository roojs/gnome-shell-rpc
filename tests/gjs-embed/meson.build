executable(
  'gjs-embed',
  files(
    meson.project_source_root() / 'src' / 'ApplicationInterface.vala',
    meson.project_source_root() / 'src' / 'Debug.vala',
  ),
  'namespace.vala',
  'Application.vala',
  gjs_embed_config,
  dependencies: gjs_shell_deps + [libdex_dep],
  vala_args: gjs_shell_vala_args + libdex_vala_args,
  install: false,
)
