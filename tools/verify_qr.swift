#!/usr/bin/env swift
// 用法: swift verify_qr.swift <png 路径>
// 用系统 Vision 框架解码图片里的二维码，自检生成结果。零依赖。

import Foundation
import CoreGraphics
import ImageIO
import Vision

guard CommandLine.arguments.count >= 2 else {
    print("usage: swift verify_qr.swift <image>")
    exit(1)
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    print("❌ 无法读取图片: \(url.path)")
    exit(1)
}

let request = VNDetectBarcodesRequest()
let handler = VNImageRequestHandler(cgImage: image, options: [:])
do {
    try handler.perform([request])
} catch {
    print("❌ Vision 识别失败: \(error.localizedDescription)")
    exit(1)
}

if let obs = request.results?.first as? VNBarcodeObservation,
   let value = obs.payloadStringValue {
    print("✅ 解码成功，内容: \(value)")
} else {
    print("❌ 未检测到二维码")
    exit(1)
}
