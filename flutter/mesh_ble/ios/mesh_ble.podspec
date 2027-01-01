#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint mesh_ble.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'mesh_ble'
  s.version          = '0.0.1'
  s.summary          = 'Encrypted messages between nearby phones.'
  s.description      = <<-DESC
Encrypted messages between nearby phones.
                       DESC
  s.homepage         = 'http://example.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Your Company' => 'email@example.com' }
  s.source           = { :path => '.' }
  s.source_files = 'mesh_ble/Sources/mesh_ble/**/*'
  # Made by build-rust.sh.
  s.vendored_frameworks = 'mesh_ble/MeshNode.xcframework'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'

  # If your plugin requires a privacy manifest, for example if it uses any
  # required reason APIs, update the PrivacyInfo.xcprivacy file to describe your
  # plugin's privacy impact, and then uncomment this line. For more information,
  # see https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  # s.resource_bundles = {'mesh_ble_privacy' => ['mesh_ble/Sources/mesh_ble/PrivacyInfo.xcprivacy']}
end
