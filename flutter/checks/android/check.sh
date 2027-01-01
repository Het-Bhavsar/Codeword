#!/bin/sh
# Compiles the Android code and runs its Rust bridge, without an Android SDK.
#   check.sh <kotlinc> <android.jar> <flutter_embedding.jar>[:<annotation-jvm.jar>]
# First: cargo build --release -p mesh-node
set -e
cd "$(dirname "$0")"
root=$(cd ../../.. && pwd)
src=$root/flutter/mesh_ble/android/src/main/kotlin/dev/meshchat/mesh_ble
out=$(mktemp -d)
# The Android build makes this class from the resources.
echo 'package dev.meshchat.mesh_ble; object R { object drawable { const val ic_notification = 1 } }' > "$out/R.kt"
"$1" -cp "$2:$3" -jvm-target 17 -d "$out/plugin.jar" "$src" "$out/R.kt"
echo "Android code: compiles"
"$1" -include-runtime -jvm-target 17 -d "$out/test.jar" "$src/MeshNative.kt" NodeTest.kt
java -cp "$out/test.jar" dev.meshchat.mesh_ble.NodeTestKt "$root/target/release/libmesh_node.so"
