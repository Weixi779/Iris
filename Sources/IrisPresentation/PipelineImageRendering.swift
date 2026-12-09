//
//  PipelineImageRendering.swift
//  IrisPresentation
//
//  Created by weixi on 2026/12/9.
//  Copyright © 2026 Iris. All rights reserved.
//

import Iris

/// Adopts the Pipeline that loads images for the renderer's host.
@MainActor
package protocol PipelineImageRendering {
    mutating func bind(to pipeline: ImagePipeline)
}

@MainActor
func bindRenderer<Renderer>(_ renderer: Renderer, to pipeline: ImagePipeline) -> Renderer {
    guard var pipelineRenderer = renderer as? any PipelineImageRendering else { return renderer }
    pipelineRenderer.bind(to: pipeline)
    return pipelineRenderer as? Renderer ?? renderer
}
