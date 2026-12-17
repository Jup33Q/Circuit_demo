#!/usr/bin/env swift
// 用法: swift make_qr.swift <内容> [输出文件.png]
// 例:   swift make_qr.swift "hellorc://device/amp01"
//
// 用系统自带 Core Image 的 CIFilter.qrCodeGenerator 生成二维码：
// 放大 + 白底 + 4 模块静区，输出 PNG。仅依赖 macOS 自带框架，零安装、不依赖 HTML。

import Foundation
import CoreImage
import CoreGraphics
import ImageIO

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: swift make_qr.swift <text> [out.png]\n".utf8))
    exit(1)
}

let text = CommandLine.arguments[1]
let outPath: String = {
    if CommandLine.arguments.count >= 3 { return CommandLine.arguments[2] }
    let safe = text
        .replacingOccurrences(of: "://", with: "-")
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: "?", with: "-")
        .replacingOccurrences(of: "=", with: "_")
        .replacingOccurrences(of: "&", with: "_")
    return "qr-\(safe).png"
}()

// 1. 生成原始 QR（CIImage 单位很小，后面放大）
guard let input = text.data(using: .utf8) else {
    FileHandle.standardError.write(Data("text 无法转为 UTF-8\n".utf8))
    exit(1)
}
guard let qrFilter = CIFilter(name: "CIQRCodeGenerator") else {
    FileHandle.standardError.write(Data("找不到 CIQRCodeGenerator 滤镜\n".utf8))
    exit(1)
}
qrFilter.setValue(input, forKey: "inputMessage")
guard let qr = qrFilter.outputImage else {
    FileHandle.standardError.write(Data("CIQRCodeGenerator 生成失败\n".utf8))
    exit(1)
}

// 2. 尺寸参数：每个模块 10px，静区 4 个模块（QR 规范值）
let scale: CGFloat = 10
let quietModules: CGFloat = 4
let extent = qr.extent
let pad = quietModules * scale
let totalW = Int((extent.width + quietModules * 2) * scale)
let totalH = Int((extent.height + quietModules * 2) * scale)

let ctx = CIContext()
guard let qrCG = ctx.createCGImage(qr, from: extent) else {
    FileHandle.standardError.write(Data("CIImage -> CGImage 失败\n".utf8))
    exit(1)
}

// 3. 白底 + 静区 + 居中绘制，输出 PNG
let outURL = URL(fileURLWithPath: outPath)
guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, "public.png" as CFString, 1, nil) else {
    FileHandle.standardError.write(Data("无法创建 PNG 输出\n".utf8))
    exit(1)
}

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let bitmap = CGContext(data: nil,
                             width: totalW,
                             height: totalH,
                             bitsPerComponent: 8,
                             bytesPerRow: 0,
                             space: colorSpace,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    FileHandle.standardError.write(Data("CGContext 创建失败\n".utf8))
    exit(1)
}

bitmap.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
bitmap.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
bitmap.interpolationQuality = .none   // 最近邻，保持模块锐利
bitmap.draw(qrCG, in: CGRect(x: pad, y: pad, width: extent.width * scale, height: extent.height * scale))

guard let finalImage = bitmap.makeImage() else {
    FileHandle.standardError.write(Data("makeImage 失败\n".utf8))
    exit(1)
}
CGImageDestinationAddImage(dest, finalImage, nil)
guard CGImageDestinationFinalize(dest) else {
    FileHandle.standardError.write(Data("写入 PNG 失败\n".utf8))
    exit(1)
}

print("✅ 已生成 \(outPath)（\(totalW)×\(totalH) px，内容：\(text)）")
