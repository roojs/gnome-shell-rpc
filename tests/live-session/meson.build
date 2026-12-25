live_panel_cube_stop_a = executable(
  'live-panel-cube-stop-a',
  'live-panel-cube-stop-a.vala',
  dependencies: [ocrpc_dep, dependency('gio-2.0'), dependency('gio-unix-2.0')],
  vala_args: ocrpc_vala_args + ['--pkg=posix'],
  build_rpath: ocrpc_rpath,
  install: false,
)

x11_dep = dependency('x11', required: false)
xtst_dep = dependency('xtst', required: false)
threads_dep = dependency('threads')
if x11_dep.found() and xtst_dep.found()
  xtest_100hz_drag = executable(
    'xtest-100hz-drag',
    'xtest-100hz-drag.c',
    dependencies: [x11_dep, xtst_dep, threads_dep],
    install: false,
  )
endif