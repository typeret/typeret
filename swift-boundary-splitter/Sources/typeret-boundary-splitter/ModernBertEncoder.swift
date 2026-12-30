import Foundation
import MLX
import MLXNN

struct ModernBertQuantization: Decodable {
    var bits: Int
    var groupSize: Int
    var mode: String?

    enum CodingKeys: String, CodingKey {
        case bits
        case groupSize = "group_size"
        case mode
    }
}

struct ModernBertEncoderConfig: Decodable {
    var vocabSize: Int
    var hiddenSize: Int
    var intermediateSize: Int
    var numHiddenLayers: Int
    var numAttentionHeads: Int
    var normEps: Float
    var normBias: Bool
    var attentionBias: Bool
    var mlpBias: Bool
    var localAttention: Int
    var globalRopeTheta: Float
    var localRopeTheta: Float
    var globalAttentionEveryNLayers: Int
    var layerTypes: [String]?

    private struct RopeEntry: Decodable {
        var ropeTheta: Float?
        enum CodingKeys: String, CodingKey {
            case ropeTheta = "rope_theta"
        }
    }

    private struct RopeParameters: Decodable {
        var fullAttention: RopeEntry?
        var slidingAttention: RopeEntry?
        enum CodingKeys: String, CodingKey {
            case fullAttention = "full_attention"
            case slidingAttention = "sliding_attention"
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vocabSize = try c.decodeIfPresent(Int.self, forKey: .vocabSize) ?? 102400
        hiddenSize = try c.decodeIfPresent(Int.self, forKey: .hiddenSize) ?? 768
        intermediateSize = try c.decodeIfPresent(Int.self, forKey: .intermediateSize) ?? 3072
        numHiddenLayers = try c.decodeIfPresent(Int.self, forKey: .numHiddenLayers) ?? 25
        numAttentionHeads = try c.decodeIfPresent(Int.self, forKey: .numAttentionHeads) ?? 12
        normEps = try c.decodeIfPresent(Float.self, forKey: .normEps)
            ?? c.decodeIfPresent(Float.self, forKey: .layerNormEps) ?? 1e-5
        normBias = try c.decodeIfPresent(Bool.self, forKey: .normBias) ?? false
        attentionBias = try c.decodeIfPresent(Bool.self, forKey: .attentionBias) ?? false
        mlpBias = try c.decodeIfPresent(Bool.self, forKey: .mlpBias) ?? false
        localAttention = try c.decodeIfPresent(Int.self, forKey: .localAttention) ?? 128
        let ropeParams = try c.decodeIfPresent(RopeParameters.self, forKey: .ropeParameters)
        globalRopeTheta = try c.decodeIfPresent(Float.self, forKey: .globalRopeTheta)
            ?? ropeParams?.fullAttention?.ropeTheta ?? 160000
        localRopeTheta = try c.decodeIfPresent(Float.self, forKey: .localRopeTheta)
            ?? ropeParams?.slidingAttention?.ropeTheta ?? 10000
        globalAttentionEveryNLayers = try c.decodeIfPresent(Int.self, forKey: .globalAttentionEveryNLayers) ?? 3
        layerTypes = try c.decodeIfPresent([String].self, forKey: .layerTypes)
    }

    enum CodingKeys: String, CodingKey {
        case vocabSize = "vocab_size"
        case hiddenSize = "hidden_size"
        case intermediateSize = "intermediate_size"
        case numHiddenLayers = "num_hidden_layers"
        case numAttentionHeads = "num_attention_heads"
        case normEps = "norm_eps"
        case layerNormEps = "layer_norm_eps"
        case normBias = "norm_bias"
        case attentionBias = "attention_bias"
        case mlpBias = "mlp_bias"
        case localAttention = "local_attention"
        case globalRopeTheta = "global_rope_theta"
        case localRopeTheta = "local_rope_theta"
        case ropeParameters = "rope_parameters"
        case globalAttentionEveryNLayers = "global_attn_every_n_layers"
        case layerTypes = "layer_types"
    }
}

final class ModernBertAttention: Module {
    let numHeads: Int
    let headDim: Int
    let scale: Float

    @ModuleInfo(key: "Wqkv") var wqkv: Linear
    @ModuleInfo(key: "Wo") var wo: Linear
    let rope: RoPE

    init(config: ModernBertEncoderConfig, isGlobal: Bool) {
        self.numHeads = config.numAttentionHeads
        self.headDim = config.hiddenSize / config.numAttentionHeads
        self.scale = 1.0 / Float(headDim).squareRoot()
        self._wqkv.wrappedValue = Linear(
            config.hiddenSize, 3 * config.hiddenSize, bias: config.attentionBias)
        self._wo.wrappedValue = Linear(
            config.hiddenSize, config.hiddenSize, bias: config.attentionBias)
        self.rope = RoPE(
            dimensions: headDim, traditional: false,
            base: isGlobal ? config.globalRopeTheta : config.localRopeTheta)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, mask: MLXArray) -> MLXArray {
        let (B, L) = (x.dim(0), x.dim(1))
        let parts = wqkv(x).split(parts: 3, axis: -1)
        let q = rope(parts[0].reshaped(B, L, numHeads, headDim).transposed(0, 2, 1, 3))
        let k = rope(parts[1].reshaped(B, L, numHeads, headDim).transposed(0, 2, 1, 3))
        let v = parts[2].reshaped(B, L, numHeads, headDim).transposed(0, 2, 1, 3)
        let out = MLXFast.scaledDotProductAttention(
            queries: q, keys: k, values: v, scale: scale,
            mask: MLXFast.ScaledDotProductAttentionMaskMode.array(mask))
        let merged = out.transposed(0, 2, 1, 3).reshaped(B, L, numHeads * headDim)
        return wo(merged)
    }
}

final class ModernBertMLP: Module {
    @ModuleInfo(key: "Wi") var wi: Linear
    @ModuleInfo(key: "Wo") var wo: Linear

    init(config: ModernBertEncoderConfig) {
        self._wi.wrappedValue = Linear(
            config.hiddenSize, config.intermediateSize * 2, bias: config.mlpBias)
        self._wo.wrappedValue = Linear(
            config.intermediateSize, config.hiddenSize, bias: config.mlpBias)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let parts = wi(x).split(parts: 2, axis: -1)
        return wo(gelu(parts[0]) * parts[1])
    }
}

final class ModernBertLayer: Module {
    let isGlobal: Bool
    @ModuleInfo(key: "attn_norm") var attnNorm: LayerNorm?
    @ModuleInfo(key: "attn") var attn: ModernBertAttention
    @ModuleInfo(key: "mlp_norm") var mlpNorm: LayerNorm
    @ModuleInfo(key: "mlp") var mlp: ModernBertMLP

    init(config: ModernBertEncoderConfig, index: Int) {
        let global: Bool
        if let types = config.layerTypes, index < types.count {
            global = types[index] == "full_attention"
        } else {
            global = index % max(1, config.globalAttentionEveryNLayers) == 0
        }
        self.isGlobal = global
        if index > 0 {
            self._attnNorm.wrappedValue = LayerNorm(
                dimensions: config.hiddenSize, eps: config.normEps,
                affine: true, bias: config.normBias)
        }
        self._attn.wrappedValue = ModernBertAttention(config: config, isGlobal: global)
        self._mlpNorm.wrappedValue = LayerNorm(
            dimensions: config.hiddenSize, eps: config.normEps,
            affine: true, bias: config.normBias)
        self._mlp.wrappedValue = ModernBertMLP(config: config)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, globalMask: MLXArray, localMask: MLXArray) -> MLXArray {
        let xn = attnNorm.map { $0(x) } ?? x
        var h = x + attn(xn, mask: isGlobal ? globalMask : localMask)
        h = h + mlp(mlpNorm(h))
        return h
    }
}

final class ModernBertEncoder: Module {
    let config: ModernBertEncoderConfig
    @ModuleInfo(key: "tok_embeddings") var tokEmbeddings: Embedding
    @ModuleInfo(key: "emb_norm") var embNorm: LayerNorm
    @ModuleInfo(key: "layers") var layers: [ModernBertLayer]
    @ModuleInfo(key: "final_norm") var finalNorm: LayerNorm

    init(config: ModernBertEncoderConfig) {
        self.config = config
        self._tokEmbeddings.wrappedValue = Embedding(
            embeddingCount: config.vocabSize, dimensions: config.hiddenSize)
        self._embNorm.wrappedValue = LayerNorm(
            dimensions: config.hiddenSize, eps: config.normEps,
            affine: true, bias: config.normBias)
        self._layers.wrappedValue = (0..<config.numHiddenLayers).map {
            ModernBertLayer(config: config, index: $0)
        }
        self._finalNorm.wrappedValue = LayerNorm(
            dimensions: config.hiddenSize, eps: config.normEps,
            affine: true, bias: config.normBias)
        super.init()
    }

    func callAsFunction(_ inputIds: MLXArray, attentionMask: MLXArray) -> MLXArray {
        let (B, L) = (inputIds.dim(0), inputIds.dim(1))
        var x = embNorm(tokEmbeddings(inputIds))
        let keyValid = attentionMask
            .expandedDimensions(axis: 1)
            .expandedDimensions(axis: 2)
            .asType(.bool)
        let globalMask = broadcast(keyValid, to: [B, 1, L, L])
        let half = config.localAttention / 2
        let idx = MLXArray(0..<L)
        let diff = abs(idx.expandedDimensions(axis: 1) - idx.expandedDimensions(axis: 0))
        let winMask = (diff .<= Int32(half))
            .expandedDimensions(axis: 0)
            .expandedDimensions(axis: 0)
        let localMask = globalMask .&& winMask
        for layer in layers {
            x = layer(x, globalMask: globalMask, localMask: localMask)
        }
        return finalNorm(x)
    }
}
