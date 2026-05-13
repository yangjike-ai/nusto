// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import Metal
import MetalKit
import simd

final class GraphRenderer: NSObject, MTKViewDelegate {

    // Input state — set from SwiftUI before each frame.
    var positions: [UUID: CGPoint] = [:]
    var nodes: [MemoryNode] = []
    var edges: [MemoryEdge] = []
    var degrees: [UUID: Int] = [:]
    var focusedId: UUID?
    var neighbours: Set<UUID> = []
    var dimmed: Set<UUID> = []
    var viewportUniforms: ViewportUniforms = ViewportUniforms(
        origin: .zero, scale: 1,
        viewportSize: SIMD2(1, 1),
        revealProgress: 1, edgesOpacity: 1)
    var showSimilarityEdges: Bool = true

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let nodePipeline: MTLRenderPipelineState
    private let edgePipeline: MTLRenderPipelineState
    private var nodeBuffer: MTLBuffer?
    private var edgeBuffer: MTLBuffer?
    private var uniformBuffer: MTLBuffer

    enum InitError: Error { case noLibrary, noFunction(String), pipelineFailed }

    init(device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw InitError.pipelineFailed }
        self.commandQueue = q

        guard let lib = device.makeDefaultLibrary() else { throw InitError.noLibrary }
        let vNode = try Self.requireFn(lib, "vertex_node")
        let fNode = try Self.requireFn(lib, "fragment_node")
        let vEdge = try Self.requireFn(lib, "vertex_edge")
        let fEdge = try Self.requireFn(lib, "fragment_edge")

        let nodeDesc = MTLRenderPipelineDescriptor()
        nodeDesc.vertexFunction = vNode
        nodeDesc.fragmentFunction = fNode
        nodeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        nodeDesc.colorAttachments[0].isBlendingEnabled = true
        nodeDesc.colorAttachments[0].rgbBlendOperation = .add
        nodeDesc.colorAttachments[0].alphaBlendOperation = .add
        nodeDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        nodeDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        nodeDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        nodeDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.nodePipeline = try device.makeRenderPipelineState(descriptor: nodeDesc)

        let edgeDesc = MTLRenderPipelineDescriptor()
        edgeDesc.vertexFunction = vEdge
        edgeDesc.fragmentFunction = fEdge
        edgeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        edgeDesc.colorAttachments[0].isBlendingEnabled = true
        edgeDesc.colorAttachments[0].rgbBlendOperation = .add
        edgeDesc.colorAttachments[0].alphaBlendOperation = .add
        edgeDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        edgeDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        edgeDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        edgeDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.edgePipeline = try device.makeRenderPipelineState(descriptor: edgeDesc)

        guard let ub = device.makeBuffer(length: MemoryLayout<ViewportUniforms>.stride,
                                         options: .storageModeShared) else {
            throw InitError.pipelineFailed
        }
        self.uniformBuffer = ub
        super.init()
    }

    private static func requireFn(_ lib: MTLLibrary, _ name: String) throws -> MTLFunction {
        guard let fn = lib.makeFunction(name: name) else { throw InitError.noFunction(name) }
        return fn
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Renderer reads viewportSize off viewportUniforms set by SwiftUI;
        // nothing to do here.
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let cmd = commandQueue.makeCommandBuffer() else { return }

        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        rebuildEdgeBuffer()
        rebuildNodeBuffer()
        withUnsafePointer(to: viewportUniforms) { ptr in
            uniformBuffer.contents().copyMemory(from: ptr,
                                                byteCount: MemoryLayout<ViewportUniforms>.stride)
        }

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        if let eb = edgeBuffer, let count = edgeInstanceCount, count > 0 {
            enc.setRenderPipelineState(edgePipeline)
            enc.setVertexBuffer(eb, offset: 0, index: 0)
            enc.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 2, instanceCount: count)
        }
        if let nb = nodeBuffer, let count = nodeInstanceCount, count > 0 {
            enc.setRenderPipelineState(nodePipeline)
            enc.setVertexBuffer(nb, offset: 0, index: 0)
            enc.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    private var nodeInstanceCount: Int?
    private var edgeInstanceCount: Int?

    private func rebuildNodeBuffer() {
        var instances: [NodeInstance] = []
        instances.reserveCapacity(nodes.count)
        for n in nodes {
            guard let p = positions[n.id] else { continue }
            let degree = degrees[n.id] ?? 0
            let r = 2 + sqrt(Float(degree)) * 1.6
            let tier: Float
            if focusedId == n.id { tier = 2 }
            else if dimmed.contains(n.id) { tier = 4 }
            else if neighbours.contains(n.id) { tier = 3 }
            else if degree >= 5 { tier = 1 }
            else { tier = 0 }
            instances.append(NodeInstance(
                position: SIMD2(Float(p.x), Float(p.y)),
                radius: r, alpha: 1, colorTier: tier))
        }
        nodeInstanceCount = instances.count
        if instances.isEmpty { nodeBuffer = nil; return }
        let bytes = instances.count * MemoryLayout<NodeInstance>.stride
        if (nodeBuffer?.length ?? 0) < bytes {
            nodeBuffer = device.makeBuffer(length: bytes, options: .storageModeShared)
        }
        instances.withUnsafeBufferPointer { ub in
            nodeBuffer?.contents().copyMemory(from: ub.baseAddress!, byteCount: bytes)
        }
    }

    private func rebuildEdgeBuffer() {
        var instances: [EdgeInstance] = []
        instances.reserveCapacity(edges.count)
        for e in edges {
            if e.kind == .similarity && !showSimilarityEdges { continue }
            guard let p1 = positions[e.from], let p2 = positions[e.to] else { continue }
            let endpointDimmed = dimmed.contains(e.from) || dimmed.contains(e.to)
            let focused = focusedId.map { e.from == $0 || e.to == $0 } ?? false
            let alpha: Float
            if endpointDimmed { alpha = 0.02 }
            else if focused { alpha = 0.75 }
            else { alpha = 0.08 }
            instances.append(EdgeInstance(
                from: SIMD2(Float(p1.x), Float(p1.y)),
                to:   SIMD2(Float(p2.x), Float(p2.y)),
                alpha: alpha,
                isFocusEdge: focused ? 1 : 0))
        }
        edgeInstanceCount = instances.count
        if instances.isEmpty { edgeBuffer = nil; return }
        let bytes = instances.count * MemoryLayout<EdgeInstance>.stride
        if (edgeBuffer?.length ?? 0) < bytes {
            edgeBuffer = device.makeBuffer(length: bytes, options: .storageModeShared)
        }
        instances.withUnsafeBufferPointer { ub in
            edgeBuffer?.contents().copyMemory(from: ub.baseAddress!, byteCount: bytes)
        }
    }
}
