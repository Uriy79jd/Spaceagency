#!/bin/bash
# Builds the pad connectivity check headless: the pad mesh builders + the sim pieces they read (Foundation + simd).
# Mesh.swift is used without its Metal half (GPUMesh). Usage: tools/pad_check/build.sh [out-dir]   (Linux: needs the
# simd shim module from the harness build, SIMD_DIR=…; macOS: system simd)
set -e
R=$(cd "$(dirname "$0")/../.." && pwd); G=$R/SpaceGame
OUT=${1:-/tmp/pad_check}; mkdir -p $OUT
sed -e '/^import Metal/d' -e '/^\/\/\/ GPU mesh: one vertex/,/^}/d' $G/Renderer/Mesh.swift > $OUT/MeshCPU.swift
cat > $OUT/shim.swift <<'SHIM'
enum RaptorMesh { static let height: Float = 3.10; static let pivotY: Float = -0.13; static let exitRadius: Float = 0.665 }
extension RaptorMesh { static func build() -> [MeshPart] { [] } }
SHIM
${SWC:-swiftc} -O ${SIMD_DIR:+-I $SIMD_DIR} -module-name PadCheck $R/tools/pad_check/main.swift $OUT/shim.swift $OUT/MeshCPU.swift \
  $G/Renderer/MeshBuilder.swift $G/Renderer/Pad/*.swift $G/Engine/MathUtil.swift \
  $G/Physics/*.swift $G/Physics/Propulsion/*.swift $G/Physics/Orbit/*.swift \
  $G/Parts/PartDefinition.swift $G/Parts/PartLibrary.swift $G/Parts/HullSections.swift $G/Parts/TV1Assembly.swift $G/Parts/StackAssembly.swift \
  ${SIMD_OBJ} -o $OUT/pad_check
