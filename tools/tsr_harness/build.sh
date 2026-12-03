#!/bin/bash
# Builds the headless TSR harness from the sim sources only (Foundation + simd). Needs a Swift toolchain with simd
# (macOS). Not run in CI.
set -e
R=$(cd "$(dirname "$0")/../.." && pwd)
G=$R/SpaceGame
mkdir -p /tmp/tsr_harness
cat > /tmp/tsr_harness/shim.swift <<'SHIM'
enum RaptorMesh { static let height: Float = 3.10; static let pivotY: Float = -0.13; static let exitRadius: Float = 0.665 }
struct MeshPart {}
extension RaptorMesh { static func build() -> [MeshPart] { [] } }
SHIM
# MAIN=tools/tsr_harness/prop_checks/main.swift CHECKS= builds the propulsion checks instead of the TSR report.
# The whole sim core (Physics/ + Physics/Propulsion/), as work/organize/harness_build.sh compiles it on Linux.
swiftc -O -module-name TSRHarness "${MAIN:-$R/tools/tsr_harness/main.swift}" ${CHECKS-"$R/tools/tsr_harness/rigid_checks.swift $R/tools/tsr_harness/orbit_tests.swift"} /tmp/tsr_harness/shim.swift \
  $G/Physics/*.swift $G/Physics/Propulsion/*.swift $G/Physics/Orbit/*.swift $G/Engine/MathUtil.swift \
  $G/Parts/PartDefinition.swift $G/Parts/PartLibrary.swift $G/Parts/HullSections.swift $G/Parts/TV1Assembly.swift $G/Parts/StackAssembly.swift \
  -o /tmp/tsr_harness/tsr
