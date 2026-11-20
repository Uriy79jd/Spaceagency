import simd

// Swift mirrors of the structs in Shaders/ShaderCommon.h. Only float4x4 / SIMD4<Float> members, so layouts match.

struct FrameUniforms {
    var viewProj = matrix_identity_float4x4
    var invViewProj = matrix_identity_float4x4
    var view = matrix_identity_float4x4
    var proj = matrix_identity_float4x4
    var lightViewProj = matrix_identity_float4x4
    var cameraWorld = Vec4.zero
    var lightDir = Vec4.zero
    var lightColor = Vec4.zero
    var plumeLight0 = Vec4.zero
    var plumeLight0Color = Vec4.zero
    var plumeLight1 = Vec4.zero
    var plumeLight1Color = Vec4.zero
    var sky = Vec4.zero
    var screen = Vec4.zero
    var pad = Vec4.zero
    var pad2 = Vec4.zero
    var misc = Vec4.zero
    var scene = Vec4.zero
}

struct DrawUniforms {
    var model = matrix_identity_float4x4
    var normalMatrix = matrix_identity_float4x4
    var baseColor = Vec4.zero
    var params = Vec4.zero
    var emissive = Vec4.zero
    var extra = Vec4.zero
}

struct PlumeUniforms {
    var exitPos = Vec4.zero
    var axis = Vec4.zero
    var axisFar = Vec4.zero
    var shape = Vec4.zero
    var look = Vec4.zero
    var anim = Vec4.zero
    var ground = Vec4.zero
    var ground2 = Vec4.zero
    var ground3 = Vec4.zero
    var boundsMin = Vec4.zero
    var boundsMax = Vec4.zero
}

struct SSAOParams {
    var proj = matrix_identity_float4x4
    var invProj = matrix_identity_float4x4
    var p = Vec4.zero
}

struct CompositeParams {
    var p = Vec4.zero
    var q = Vec4.zero
}

struct QualityLevel {
    var name: String
    var renderScale: Float
    var msaa: Int
    var shadowSize: Int
    var shadowTaps: Float
    var ssao: Bool
    var bloomLevels: Int
    var plumeSteps: Int
    var groundSteps: Int
    var particleCap: Int
    var fxaa: Bool

    static let levels: [QualityLevel] = [
        QualityLevel(name: "Low", renderScale: 0.70, msaa: 1, shadowSize: 1024, shadowTaps: 0, ssao: false, bloomLevels: 5, plumeSteps: 30, groundSteps: 16, particleCap: 1200, fxaa: true),
        QualityLevel(name: "Medium", renderScale: 0.85, msaa: 2, shadowSize: 1536, shadowTaps: 1, ssao: true, bloomLevels: 5, plumeSteps: 42, groundSteps: 22, particleCap: 2200, fxaa: false),
        QualityLevel(name: "High", renderScale: 1.0, msaa: 4, shadowSize: 2048, shadowTaps: 2, ssao: true, bloomLevels: 6, plumeSteps: 56, groundSteps: 30, particleCap: 3200, fxaa: false),
    ]
}
