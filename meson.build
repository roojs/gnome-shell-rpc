project('gnome-shell-rpc', 'vala', 'c',
  version: '0.1.0',
  meson_version: '>= 0.59.0',
  license: 'GPL-2.0-or-later',
  default_options: [
    'warning_level=1',
    'prefix=/usr',
  ],
)

vala = meson.get_compiler('vala')
cc = meson.get_compiler('c')
fs = import('fs')

add_project_arguments([
  '--target-glib=2.78',
], language: 'vala')

# memfd_create (Helper paint/selection) — gcc 14 errors without this.
add_project_arguments('-D_GNU_SOURCE', language: 'c')

libmutter_18_dep = dependency(
  'libmutter-18',
  version: ['>= 50', '< 51'],
  required: false,
)
if libmutter_18_dep.found()
  mutter_api_version = '18'
  mutter_version_req = ['>= 50', '< 51']
  gnome_shell_target_major = '50'
  gnome_shell_target_ref = '50.0'
  libmutter_dep = libmutter_18_dep
else
  mutter_api_version = '16'
  mutter_version_req = ['>= 48', '< 49']
  gnome_shell_target_major = '48'
  gnome_shell_target_ref = '48.0'
  libmutter_dep = dependency('libmutter-16', version: mutter_version_req)
endif
message('mutter API @0@ (gnome-shell @1@)'.format(
  mutter_api_version,
  gnome_shell_target_major,
))
mutter_dep = [
  libmutter_dep,
  dependency('mutter-mtk-' + mutter_api_version, version: mutter_version_req),
  dependency('mutter-cogl-' + mutter_api_version, version: mutter_version_req),
  dependency('mutter-clutter-' + mutter_api_version, version: mutter_version_req),
  dependency('gio-2.0'),
  dependency('gobject-2.0'),
  dependency('glib-2.0'),
  dependency('atk'),
  dependency('graphene-gobject-1.0'),
  dependency('pango'),
  dependency('cairo'),
  dependency('x11'),
  dependency('json-glib-1.0'),
]

mutter_typelib_dir = libmutter_dep.get_variable('typelibdir')
add_project_link_arguments(['-Wl,-rpath,@0@'.format(mutter_typelib_dir)], language: 'c')

reject_private_ocrpc = find_program(
  'reject-private-ocrpc.sh',
  dirs: meson.project_source_root() / 'scripts',
)
run_command(reject_private_ocrpc, check: true)

check_libocrpc_dev = find_program(
  'check-libocrpc-dev.sh',
  dirs: meson.project_source_root() / 'scripts',
)
run_command(check_libocrpc_dev, check: true)

# libocrpc only from distro packages (roojs APT / RPM). Never link a private
# OLLMchat build tree — runtime always loads the system libocrpc.so.
ocrpc_vapi = get_option('prefix') / get_option('datadir') / 'vala' / 'vapi' / 'ocrpc.vapi'
ocrpc_hdr = get_option('prefix') / get_option('includedir') / 'ocrpc.h'
if get_option('prefix') != '/usr' and not fs.exists(ocrpc_vapi)
  # Build on a prefix install: still need dev files on the build host.
  ocrpc_vapi = '/usr/share/vala/vapi/ocrpc.vapi'
  ocrpc_hdr = '/usr/include/ocrpc.h'
endif
if not fs.exists(ocrpc_vapi) or not fs.exists(ocrpc_hdr)
  error(
    'libocrpc-dev not found (need @0@ and @1@).\n'.format(ocrpc_vapi, ocrpc_hdr) +
    '  Install from the roojs package repo — see docs/build.md.',
  )
endif
ocrpc_lib = cc.find_library('ocrpc', required: true)
ocrpc_vala_args = [
  '--pkg=ocrpc',
  '--pkg=json-glib-1.0',
]
ocrpc_dep = declare_dependency(
  dependencies: [
    dependency('gee-0.8'),
    dependency('gio-unix-2.0'),
    dependency('json-glib-1.0'),
    dependency('libsoup-3.0'),
    ocrpc_lib,
  ],
)
ocrpc_rpath = ''

libdex_dep = dependency('libdex-1')
libdex_vala_args = ['--pkg=libdex-1', '--pkg=posix']

vapigen = find_program('vapigen', required: true)

if get_option('gnome_shell_client_libs').enabled()
  gvc_gir_dir = '/usr/share/gnome-shell'
  if not fs.exists(gvc_gir_dir / 'Gvc-1.0.gir')
    error('Gvc-1.0.gir not found at @0@ — install gnome-shell (reference GIRs)'.format(gvc_gir_dir))
  endif
  g_ir_compiler_wrapper = configure_file(
    input: meson.project_source_root() / 'gnome-shell/client-libs/g-ir-compiler-wrapper.sh',
    output: 'g-ir-compiler-wrapper.sh',
    configuration: {
      'G_IR_COMPILER': '/usr/bin/g-ir-compiler',
      'MUTTER_GIR_DIR': mutter_typelib_dir,
      'META_GIR_DIR': meson.project_source_root() / 'src' / 'meta-mini',
      'GVC_GIR_DIR': gvc_gir_dir,
    },
  )
  meson.override_find_program('g-ir-compiler', g_ir_compiler_wrapper)
endif

subdir('gnome-shell')
subdir('vapi')
subdir('src')
subdir('tests')
subdir('data')

# Weston places an unpositioned X client at random. This interposes
# XSetWMNormalHints in gsr-server so the nested stage claims a position.
shared_library('gsr-nested-place',
  'scripts/gsr-nested-place.c',
  dependencies: [dependency('x11'), cc.find_library('dl')],
  install: false,
)

if get_option('gnome_shell_client_libs').enabled() and gnome_shell_vendor_root != ''
  subdir('gnome-shell/client-libs')
endif
