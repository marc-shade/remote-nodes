// Standalone parity check, excluded from both applications.
// The reference kernel comes from rootshellVNC's VNCBrightnessPresenter.
// Copyright (c) 2026 Rootshell LLC, Kit Knox. See Vendor/rootshell-vnc/LICENSE.
// Keep the legacy Core Image path here so SDK deprecations cannot silently
// change which implementation serves as the reference.
import CoreImage
import Foundation
import CoreGraphics
import CryptoKit

@main struct Compare {
    enum Failure: Error { case unrendered, invalidPixels, mismatched }
    private static let original = #"""
        kernel vec4 vncBrightness(__sample color, float gain) {
            if (gain <= 1.0) {
                return color;
            }

            float alpha = color.a;
            vec3 base = color.rgb / max(alpha, 0.0001);
            float brightness = max(base.r, max(base.g, base.b));
            float highlightWeight = smoothstep(0.18, 0.82, brightness);
            float appliedGain = mix(1.0, gain, highlightWeight);
            vec3 boosted = color.rgb * appliedGain;

            float amount = 1.0 + (appliedGain - 1.0) * 0.5;
            float outputLuma = dot(boosted, vec3(0.2126, 0.7152, 0.0722));
            boosted = max(mix(vec3(outputLuma), boosted, amount), vec3(0.0));
            return vec4(boosted, alpha);
        }
        """#
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 2 else { exit(64) }
        let url = URL(fileURLWithPath: args[1])
        let newKernel = try CIColorKernel(functionName: "vncBrightness", fromMetalLibraryData: Data(contentsOf: url))
        guard let old = CIColorKernel(source: original), let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        else { throw Failure.unrendered }
        let ci = CIContext(options: [.cacheIntermediates: false, .workingColorSpace:space, .workingFormat: CIFormat.RGBAh])
        let w = 256, h = 256
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        func render(_ image: CIImage, _ kernel: CIColorKernel, _ gain: Float) throws -> [UInt16] {
            guard let boosted = kernel.apply(extent: rect, roiCallback: { _, area in area }, arguments:[image,gain])
            else { throw Failure.unrendered }
            var out = [UInt16](repeating: UInt16.max, count:w*h*4)
            out.withUnsafeMutableBytes { bytes in
                ci.render(boosted, toBitmap:bytes.baseAddress!, rowBytes:w*8, bounds:rect, format:.RGBAh, colorSpace:space)
            }
            guard !out.contains(UInt16.max), out.contains(where:{ $0 > 0 }) else { throw Failure.invalidPixels }
            return out
        }
        var problems = 0
        for plane in 0...2 {
            var bytes = Data(capacity: w*h*4)
            for y in 0..<h {
                for x in 0..<w {
                    let alpha = plane == 2 ? y : 255
                    for c in [x, y, (x + 2*y) % 256] { bytes.append(UInt8(c*alpha/255)) }
                    bytes.append(UInt8(alpha))
                }
            }
            let source = CIImage(bitmapData:bytes,bytesPerRow:w*4,size:rect.size,format:.RGBA8,
                    colorSpace:plane == 0 ? CGColorSpace(name:CGColorSpace.sRGB)! : space)
            var prior: [UInt16]?
            for gain: Float in [1,1.25,1.5,2,3.25,8,16] {
                let a = try render(source,old,gain)
                let b = try render(source,newKernel,gain)
                guard a != prior else { throw Failure.invalidPixels }
                prior = a
                var changed = 0
                var maxDiff = 0
                for i in a.indices where a[i] != b[i] {
                    changed += 1
                    maxDiff = max(maxDiff,abs(Int(a[i]) - Int(b[i])))
                }
                print("plane=\(plane) gain=\(gain) changedChannels=\(changed) maxULP=\(maxDiff)")
                if changed > 0 { problems += 1 }
            }
        }
        if problems > 0 { print("Mismatch in \(problems) outputs"); exit(1) }
        print("All 21 complete RGBA half-float images identical, including the alpha ramp.")
    }
}
