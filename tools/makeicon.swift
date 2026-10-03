// Kullanım: swift makeicon.swift <girdi.jpg> <cikti.png>
// Üretilen görselden squircle bölgesini kırpar, macOS ölçülerinde şeffaf PNG üretir.
import AppKit

let args = CommandLine.arguments
guard let src = NSImage(contentsOfFile: args[1]),
      let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else { exit(1) }

let scale = CGFloat(cg.width) / 1024
// Kaynak görseldeki ikon yüzeyi (~212...812 px)
let crop = CGRect(x: 214 * scale, y: 214 * scale, width: 596 * scale, height: 596 * scale)
guard let face = cg.cropping(to: crop) else { exit(1) }

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
// Apple şablonu: 1024 kanvas içinde 824 px ikon, ~185 px köşe yarıçapı
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil))
ctx.clip()
ctx.draw(face, in: rect)

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
