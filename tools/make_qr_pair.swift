#!/usr/bin/env swift
// 用法: swift make_qr_pair.swift <qrId> [host] [输出目录]
// 例:   swift make_qr_pair.swift amp01 192.168.3.66
//
// 一次生成 A/B 两张二维码（多 slot 动态面板）：
//   内容 hellorc://device/<qrId>?host=<host>&slot=A 与 …&slot=B
// 复用 make_qr.swift 的 Core Image 逻辑（CIFilter(name: "CIQRCodeGenerator")，
// 放大 + 白底 + 4 模块静区），另用 NSAttributedString/CGContext 把标题 A/B
// 画进 PNG 顶部，输出 qr-A.png / qr-B.png；再把两张**左右拼接**成 qr-pair.png
// 并 open（一张图同时展示 A/B，方便打印/对照扫码）。
// 仅依赖 macOS 自带框架，零安装、不依赖 HTML。

import Foundation
import CoreImage
import CoreGraphics
import AppKit
import ImageIO

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: swift make_qr_pair.swift <qrId> [host] [outDir]\n".utf8))
    exit(1)
}

let qrId = CommandLine.arguments[1]
let host: String? = {
    guard CommandLine.arguments.count >= 3,
          !CommandLine.arguments[2].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    return CommandLine.arguments[2]
}()
let outDir = CommandLine.arguments.count >= 4 ? CommandLine.arguments[3] : "."

// MARK: - 单张 QR 生成（QR 本体 + 顶部标题）

/// 生成一张带标题的 QR PNG，返回输出路径；失败即 exit(1)
func makeLabeledQR(label: String, content: String, outPath: String) {
    // 1. 生成原始 QR（CIImage 单位很小，后面放大）
    guard let input = content.data(using: .utf8) else {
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

    // 2. 尺寸参数：每个模块 10px，静区 4 个模块（QR 规范值）；顶部留标题带
    let scale: CGFloat = 10
    let quietModules: CGFloat = 4
    let extent = qr.extent
    let pad = quietModules * scale
    let qrW = extent.width * scale
    let qrH = extent.height * scale
    let titleBand: CGFloat = 72          // 顶部标题带高度（含上边距）
    let quietPx = quietModules * scale   // 静区像素（4 模块 × scale）
    let totalW = Int(qrW + quietPx * 2)
    let totalH = Int(qrH + quietPx * 2 + titleBand)

    let ctx = CIContext()
    guard let qrCG = ctx.createCGImage(qr, from: extent) else {
        FileHandle.standardError.write(Data("CIImage -> CGImage 失败\n".utf8))
        exit(1)
    }

    // 3. 白底画布：CGContext 原点在主屏坐标系是"左下"，标题带放顶部 = 大 y 一侧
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

    // QR 本体：底部对齐（上面留出标题带）
    bitmap.draw(qrCG, in: CGRect(x: pad, y: 0, width: qrW, height: qrH))

    // 4. 标题（A / B）用 NSAttributedString 画进顶部标题带，水平居中
    let titleAttr = NSAttributedString(string: label, attributes: [
        .font: NSFont.systemFont(ofSize: 48, weight: .bold),
        .foregroundColor: NSColor.black,
    ])
    let titleSize = titleAttr.size()
    let titleX = (CGFloat(totalW) - titleSize.width) / 2
    let titleY = CGFloat(totalH) - titleBand + (titleBand - titleSize.height) / 2
    let nsCtx = NSGraphicsContext(cgContext: bitmap, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    titleAttr.draw(at: CGPoint(x: titleX, y: titleY))
    NSGraphicsContext.restoreGraphicsState()

    // 5. 输出 PNG
    let outURL = URL(fileURLWithPath: outPath)
    guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, "public.png" as CFString, 1, nil) else {
        FileHandle.standardError.write(Data("无法创建 PNG 输出\n".utf8))
        exit(1)
    }
    guard let finalImage = bitmap.makeImage() else {
        FileHandle.standardError.write(Data("makeImage 失败\n".utf8))
        exit(1)
    }
    CGImageDestinationAddImage(dest, finalImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        FileHandle.standardError.write(Data("写入 PNG 失败\n".utf8))
        exit(1)
    }
    print("✅ 已生成 \(outPath)（\(totalW)×\(totalH) px，内容：\(content)）")
}

// MARK: - A/B 两张

let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
var paths: [String] = []
for slot in ["A", "B"] {
    var content = "hellorc://device/\(qrId)"
    if let host {
        content += "?host=\(host)"
    }
    content += (host == nil ? "?" : "&") + "slot=\(slot)"
    let outPath = dirURL.appendingPathComponent("qr-\(slot).png").path
    makeLabeledQR(label: slot, content: content, outPath: outPath)
    paths.append(outPath)
}

// MARK: - 拼接：A/B 左右并排成一张 qr-pair.png，一起打开

let combinedPath = URL(fileURLWithPath: outDir, isDirectory: true)
    .appendingPathComponent("qr-pair.png").path

let gap: CGFloat = 48
let loaded: [CGImage] = paths.compactMap { p in
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    return img
}
guard loaded.count == 2 else {
    FileHandle.standardError.write(Data("读取生成的 QR PNG 失败\n".utf8))
    exit(1)
}
let combW = loaded[0].width + loaded[1].width + Int(gap)
let combH = max(loaded[0].height, loaded[1].height)
let combColorSpace = CGColorSpaceCreateDeviceRGB()
guard let comb = CGContext(data: nil,
                           width: combW,
                           height: combH,
                           bitsPerComponent: 8,
                           bytesPerRow: 0,
                           space: combColorSpace,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    FileHandle.standardError.write(Data("拼接 CGContext 创建失败\n".utf8))
    exit(1)
}
comb.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
comb.fill(CGRect(x: 0, y: 0, width: combW, height: combH))
let rectA = CGRect(x: 0, y: 0,
                   width: CGFloat(loaded[0].width), height: CGFloat(loaded[0].height))
let rectB = CGRect(x: CGFloat(loaded[0].width) + gap, y: 0,
                   width: CGFloat(loaded[1].width), height: CGFloat(loaded[1].height))
comb.draw(loaded[0], in: rectA)
comb.draw(loaded[1], in: rectB)
guard let combImage = comb.makeImage(),
      let combDest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: combinedPath) as CFURL,
                                                      "public.png" as CFString, 1, nil) else {
    FileHandle.standardError.write(Data("创建拼接 PNG 失败\n".utf8))
    exit(1)
}
CGImageDestinationAddImage(combDest, combImage, nil)
guard CGImageDestinationFinalize(combDest) else {
    FileHandle.standardError.write(Data("写入拼接 PNG 失败\n".utf8))
    exit(1)
}
print("✅ 已拼接 \(combinedPath)（\(combW)×\(combH) px）")

// 一起打开拼接图（单张 qr-A.png / qr-B.png 也保留在磁盘上，供单独扫）
NSWorkspace.shared.open(URL(fileURLWithPath: combinedPath))
print("已打开：\(combinedPath)")
