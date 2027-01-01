#!/bin/sh
# Type-checks the iPhone code and runs its Rust bridge, on Linux with Swift.
# First: cargo build --release -p mesh-node
set -e
cd "$(dirname "$0")"
root=$(cd ../../.. && pwd)
src=$root/flutter/mesh_ble/ios/mesh_ble/Sources/mesh_ble
out=$(mktemp -d)
for m in CoreBluetooth Network Security LocalAuthentication UserNotifications Flutter UIKit UniformTypeIdentifiers; do
  swiftc -emit-module -parse-as-library -module-name $m $m.swift -o "$out/$m.swiftmodule"
done
swiftc -typecheck -swift-version 5 -I "$out" -I "$root/node/include" "$src"/*.swift
echo "iPhone code: types check against the stand-ins"
swiftc -parse-as-library -I "$root/node/include" "$src/MeshNode.swift" NodeTest.swift \
  -L "$root/target/release" -lmesh_node -Xlinker -rpath -Xlinker "$root/target/release" -o "$out/test"
"$out/test"
