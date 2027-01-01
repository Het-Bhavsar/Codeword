#!/bin/sh
# Builds the Rust engine into the plugin. Run it before `flutter run`, and
# again after changing any Rust code.
#   build-rust.sh android   needs the Android NDK and `cargo install cargo-ndk`
#   build-rust.sh ios       needs a Mac with Xcode
set -e
cd "$(dirname "$0")"
here=$(pwd)
cd ../..
case "$1" in
android)
  rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
  # The NDK itself has assumed NEON on 32-bit phones since r21. The speech code needs it.
  export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS="-C target-feature=+neon"
  cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -o "$here/android/src/main/jniLibs" build --release -p mesh-node
  ;;
ios)
  rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
  export IPHONEOS_DEPLOYMENT_TARGET=15.0
  cargo build --release -p mesh-node --target aarch64-apple-ios
  cargo build --release -p mesh-node --target aarch64-apple-ios-sim
  # Flutter builds simulator apps for Intel Macs too.
  cargo build --release -p mesh-node --target x86_64-apple-ios
  mkdir -p target/ios-sim
  lipo -create -output target/ios-sim/libmesh_node.a \
    target/aarch64-apple-ios-sim/release/libmesh_node.a target/x86_64-apple-ios/release/libmesh_node.a
  rm -rf "$here/ios/mesh_ble/MeshNode.xcframework"
  xcodebuild -create-xcframework \
    -library target/aarch64-apple-ios/release/libmesh_node.a -headers node/include \
    -library target/ios-sim/libmesh_node.a -headers node/include \
    -output "$here/ios/mesh_ble/MeshNode.xcframework"
  ;;
*) echo "usage: $0 android|ios" >&2; exit 1 ;;
esac
