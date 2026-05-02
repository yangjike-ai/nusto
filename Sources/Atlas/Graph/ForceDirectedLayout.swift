// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import Foundation

enum ForceDirectedLayout {
    static func compute(
        nodes: [MemoryNode],
        edges: [MemoryEdge],
        bounds: CGRect = CGRect(x: 0, y: 0, width: 1200, height: 800),
        iterations: Int = 200
    ) -> [UUID: CGPoint] {
        guard !nodes.isEmpty else { return [:] }

        var positions: [UUID: CGPoint] = [:]
        // Initialize: cluster by project, then random within cluster
        var projectBuckets: [String: [MemoryNode]] = [:]
        for node in nodes {
            let key = node.projectCwd ?? "global"
            projectBuckets[key, default: []].append(node)
        }
        var clusterIndex = 0
        let clusterCount = max(1, projectBuckets.count)
        for (_, group) in projectBuckets {
            let angle = (Double(clusterIndex) / Double(clusterCount)) * 2 * .pi
            let centerX = bounds.midX + cos(angle) * (bounds.width * 0.25)
            let centerY = bounds.midY + sin(angle) * (bounds.height * 0.25)
            for node in group {
                let dx = Double.random(in: -100...100)
                let dy = Double.random(in: -100...100)
                positions[node.id] = CGPoint(x: centerX + dx, y: centerY + dy)
            }
            clusterIndex += 1
        }

        // Compute spring force iterations
        let springLength: Double = 80
        let springStiffness: Double = 0.05
        let repulsion: Double = 8000
        let damping: Double = 0.9

        var velocities: [UUID: CGPoint] = nodes.reduce(into: [:]) { $0[$1.id] = .zero }

        let edgeMap: [UUID: [(UUID, Double)]] = edges.reduce(into: [:]) { result, edge in
            result[edge.from, default: []].append((edge.to, edge.weight))
            result[edge.to, default: []].append((edge.from, edge.weight))
        }

        for _ in 0..<iterations {
            var forces: [UUID: CGPoint] = [:]
            for node in nodes {
                var fx: Double = 0, fy: Double = 0
                guard let posA = positions[node.id] else { continue }
                // Repulsion
                for other in nodes where other.id != node.id {
                    guard let posB = positions[other.id] else { continue }
                    let dx = Double(posA.x - posB.x)
                    let dy = Double(posA.y - posB.y)
                    let d2 = max(0.01, dx * dx + dy * dy)
                    let f = repulsion / d2
                    fx += dx / sqrt(d2) * f
                    fy += dy / sqrt(d2) * f
                }
                // Spring (attraction along edges)
                for (otherID, weight) in edgeMap[node.id] ?? [] {
                    guard let posB = positions[otherID] else { continue }
                    let dx = Double(posA.x - posB.x)
                    let dy = Double(posA.y - posB.y)
                    let d = sqrt(dx * dx + dy * dy)
                    let displacement = d - springLength
                    let f = springStiffness * displacement * weight
                    if d > 0 {
                        fx -= (dx / d) * f
                        fy -= (dy / d) * f
                    }
                }
                forces[node.id] = CGPoint(x: fx, y: fy)
            }
            // Apply
            for node in nodes {
                let vel = velocities[node.id] ?? .zero
                let force = forces[node.id] ?? .zero
                let newVel = CGPoint(
                    x: (vel.x + CGFloat(force.x)) * CGFloat(damping),
                    y: (vel.y + CGFloat(force.y)) * CGFloat(damping)
                )
                velocities[node.id] = newVel
                if var pos = positions[node.id] {
                    pos.x += newVel.x
                    pos.y += newVel.y
                    pos.x = max(20, min(bounds.maxX - 20, pos.x))
                    pos.y = max(20, min(bounds.maxY - 20, pos.y))
                    positions[node.id] = pos
                }
            }
        }
        return positions
    }
}
