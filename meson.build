project('sloptoot', 'c',
  version : '1.4.7',
  default_options : [
    'c_std=c23',
    'warning_level=2',
    'werror=true',
  ],
)

curl_dep = dependency('libcurl', required : false)

# macOS ships Apple's libcurl 8.7.1 (March 2024): years behind upstream, with
# published advisories Apple has not backported. Homebrew's curl is keg-only, so
# pkg-config never sees it by default — locate the keg and build the dependency
# from its own pkg-config flags before falling back to the system copy. Linux
# distros patch libcurl promptly, so the system copy is fine there.
if host_machine.system() == 'darwin'
  brew = find_program('brew', required : false)
  pkg_config = find_program('pkg-config', required : false)
  if brew.found() and pkg_config.found()
    brew_prefix = run_command(brew, '--prefix', 'curl', check : false)
    if brew_prefix.returncode() == 0
      curl_pc_dir = brew_prefix.stdout().strip() / 'lib' / 'pkgconfig'
      curl_env = ['PKG_CONFIG_PATH=' + curl_pc_dir]
      curl_cflags = run_command(pkg_config, '--cflags', 'libcurl',
                                env : curl_env, check : false)
      curl_libs = run_command(pkg_config, '--libs', 'libcurl',
                              env : curl_env, check : false)
      curl_version = run_command(pkg_config, '--modversion', 'libcurl',
                                 env : curl_env, check : false)
      if curl_cflags.returncode() == 0 and curl_libs.returncode() == 0
        curl_dep = declare_dependency(
          compile_args : curl_cflags.stdout().strip().split(),
          link_args : curl_libs.stdout().strip().split(),
        )
        message('libcurl: Homebrew ' + curl_version.stdout().strip())
      endif
    endif
  endif
endif

if not curl_dep.found()
  curl_dep = dependency('libcurl', required : true)
  message('libcurl: system ' + curl_dep.version())
endif

cjson_dep = dependency('libcjson', fallback : ['cjson', 'libcjson_dep'])

sqlite_dep = dependency('sqlite3', required : true)

png_dep = dependency('libpng', required : true)
jpeg_dep = dependency('libjpeg', required : true)
nsgif_dep = dependency('libnsgif', required : true)
webp_dep = dependency('libwebp', required : true)
webpdemux_dep = dependency('libwebpdemux', required : true)

common_args = []
if host_machine.system() != 'darwin'
  common_args += ['-D_GNU_SOURCE']
endif

conf_data = configuration_data()
conf_data.set('SLOPTOOT_VERSION', meson.project_version())
version_h = configure_file(
  input : 'src/version.h.in',
  output : 'version.h',
  configuration : conf_data,
)

deps = [curl_dep, cjson_dep, sqlite_dep, png_dep, jpeg_dep, nsgif_dep,
        webp_dep, webpdemux_dep]
src = files(
  'src/main.c',
  'src/base64.c',
  'src/http.c',
  'src/json_helpers.c',
  'src/config.c',
  'src/browser.c',
  'src/loopback.c',
  'src/oauth.c',
  'src/toot.c',
  'src/cache.c',
  'src/media_cache.c',
  'src/timeline.c',
  'src/edit.c',
  'src/view.c',
  'src/image.c',
  'src/kitty.c',
)

if host_machine.system() == 'darwin'
  src += files('src/sha256_apple.c')
else
  crypto_dep = dependency('libcrypto', required : true)
  deps += [crypto_dep]
  src += files('src/sha256_posix.c')
endif

executable('sloptoot', src + version_h,
  dependencies : deps,
  c_args : common_args,
  install : true,
)

test('crypto', executable('crypto_test', 'tests/crypto_test.c',
  'src/base64.c',
  (host_machine.system() == 'darwin' ? files('src/sha256_apple.c')
                                     : files('src/sha256_posix.c')),
  include_directories : 'src',
  dependencies : (host_machine.system() == 'darwin' ? []
                                                    : dependency('libcrypto')),
  c_args : common_args,
))

test('config', executable('config_test', 'tests/config_test.c',
  'src/config.c',
  include_directories : 'src',
  c_args : common_args,
))

test('loopback', executable('loopback_test', 'tests/loopback_test.c',
  'src/loopback.c',
  include_directories : 'src',
  c_args : common_args,
))

test('cache', executable('cache_test', 'tests/cache_test.c',
  'src/cache.c',
  'src/json_helpers.c',
  include_directories : 'src',
  dependencies : [cjson_dep, sqlite_dep],
  c_args : common_args,
))

test('media_cache', executable('media_cache_test', 'tests/media_cache_test.c',
  'src/media_cache.c',
  'src/http.c',
  (host_machine.system() == 'darwin' ? files('src/sha256_apple.c')
                                     : files('src/sha256_posix.c')),
  include_directories : 'src',
  dependencies : [curl_dep,
                  (host_machine.system() == 'darwin' ? []
                                                     : dependency('libcrypto'))],
  c_args : common_args,
))

test('image', executable('image_test', 'tests/image_test.c',
  'src/image.c',
  include_directories : ['src', 'tests'],
  dependencies : [png_dep, jpeg_dep, nsgif_dep, webp_dep, webpdemux_dep],
  c_args : common_args,
))
