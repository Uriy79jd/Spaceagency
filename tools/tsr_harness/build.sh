#!/bin/bash
# Builds the headless TSR harness from the sim sources only (Foundation + simd). Needs a Swift toolchain with simd
# (macOS). Not run in CI.
set -e
R=$(cd "$(dirname "$0")/../.." && pwd)
G=$R/SpaceGame
mkdir -p /tmp/tsr_harness
cat > /tmp/tsr_harness/shim.swift <<'SHIM'
enum RaptorMesh { static let height: Float = 3.10; static let pivotY: Float = -0.13; static let exitRadius: Float = 0.665 }
SHIM
swiftc -O -module-name TSRHarness "$R/tools/tsr_harness/main.swift" "$R/tools/tsr_harness/rigid_checks.swift" /tmp/tsr_harness/shim.swift \
  $G/Physics/RaptorSim.swift $G/Physics/NozzleFlow.swift $G/Physics/Atmosphere.swift $G/Physics/Gimbal.swift \
  $G/Physics/ImpingementSystem.swift $G/Physics/FlightSim*.swift $G/Physics/FlightBody.swift $G/Physics/OrbitFrames.swift \
  $G/Physics/FlightTelemetry.swift $G/Physics/MassProperties.swift $G/Physics/RigidBody.swift $G/Physics/Aero.swift \
  $G/Physics/Structure.swift $G/Physics/Craft.swift $G/Physics/CraftFlight.swift $G/Physics/FlightGround.swift $G/Physics/FlightWater.swift $G/Physics/PlanetSurface.swift $G/Engine/MathUtil.swift \
  $G/Parts/PartDefinition.swift $G/Parts/PartLibrary.swift $G/Parts/TV1Assembly.swift $G/Parts/StackAssembly.swift \
  -o /tmp/tsr_harness/tsr
