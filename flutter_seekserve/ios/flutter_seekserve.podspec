require 'yaml'

manifest = YAML.safe_load(File.read(File.join(__dir__, '..', 'pubspec.yaml')))

Pod::Spec.new do |s|
  s.name             = 'flutter_seekserve'
  s.version          = manifest.fetch('version')
  s.summary          = 'Flutter FFI plugin for SeekServe torrent streaming SDK.'
  s.description      = <<-DESC
SeekServe provides torrent-based video streaming with HTTP Range support,
fast seek, and offline caching via a C API wrapped with dart:ffi.
                       DESC
  s.homepage         = 'https://github.com/mapo80/seekserve'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'SeekServe' => 'seekserve@example.com' }
  s.source           = { :path => '.' }

  s.platform         = :ios, '15.0'
  s.dependency       'Flutter'
  s.swift_version    = '5.0'

  # Trampoline file that references all ss_* symbols so the linker
  # keeps them alive (Dart FFI uses dlsym at runtime).
  s.source_files = 'Classes/**/*'

  # Pre-built static XCFramework (built by scripts/build-flutter-natives.sh)
  s.vendored_frameworks = 'Frameworks/seekserve.xcframework'
  s.static_framework = true

  # System frameworks required by libtorrent / seekserve
  s.frameworks = 'SystemConfiguration'

  # Link C++ standard library and system libs (libtorrent is C++)
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64',
    'OTHER_LDFLAGS' => '-lc++ -lsqlite3 -lz',
  }

end
