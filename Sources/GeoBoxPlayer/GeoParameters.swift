import Foundation

struct GeoSides: Codable, Equatable {
    var left = 0.0, right = 0.0, top = 0.0, bottom = 0.0
    var values: [Double] { [left,right,top,bottom] }
    func scaled(_ w: Int, _ h: Int) -> SIMD4<Float> {
        SIMD4(Float(left)/Float(w),Float(right)/Float(w),Float(top)/Float(h),Float(bottom)/Float(h))
    }
}

struct GeoRGB: Codable, Equatable {
    var r = 0.0, g = 0.0, b = 0.0
    init(_ value: Double = 0) { r = value; g = value; b = value }
    func within(_ range: ClosedRange<Double>) -> Bool { [r,g,b].allSatisfy(range.contains) }
    func vector(_ divisor: Float, _ extra: Float = 0) -> SIMD4<Float> {
        SIMD4(Float(r)/divisor,Float(g)/divisor,Float(b)/divisor,extra)
    }
}

// Map the source into a rectangle on the original canvas. Offsets are
// fractions of that canvas so all three channels sample the same seam.
struct GeoFraming: Codable, Equatable {
    var zoomX = 100.0, zoomY = 100.0
    var x = 0.0, y = 0.0

    var valid: Bool {
        (1...1600).contains(zoomX) && (1...1600).contains(zoomY)
            && abs(x) <= 4 && abs(y) <= 4
    }

    func sample(_ rect: CGRect) -> CGRect {
        guard self != GeoFraming() else { return rect }
        let sx = 100 / zoomX, sy = 100 / zoomY
        return CGRect(x: 0.5 + (rect.minX - 0.5 - x) * sx,
                      y: 0.5 + (rect.minY - 0.5 - y) * sy,
                      width: rect.width * sx, height: rect.height * sy)
    }

}

struct GeoParameters: Codable, Equatable {
    static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    var inputW = 3840, inputH = 2160, width = 1920, height = 1080
    var zoomH = 3, zoomV = 1, panH = 1, panV = 1
    var overlap = GeoSides(), edge = GeoSides(), mask = GeoSides(), shift = GeoSides()
    var transition = GeoRGB(220), blendGain = GeoRGB(100)
    var offsets = Array(repeating:GeoRGB(),count:9)
    var corner = GeoSides()
    var colorGain = GeoRGB(100), colorOffset = GeoRGB()
    var brightness = 50.0, contrast = 50.0, hue = 50.0, saturation = 50.0, sharpness = 50.0
    var pitch = 64.0
    var columns = 2
    var rows: Int { columns == 9 ? 5 : min(3,columns) }
    var points = Array(repeating:CGPoint.zero,count:4)
    // Missing keys in pre-Build 13 projects mean identity.
    var wallFrame: GeoFraming?
    var panelFrame: GeoFraming?
    // Input matte is removed before framing, so Fit and Reset operate on artwork.
    var inputBand: InputBand?
    var contentHeight: Double { Double(inputH) * (inputBand?.span ?? 1) }

    var crop: CGRect {
        let r = (wallFrame ?? GeoFraming()).sample(panelCrop)
        guard let band = inputBand else { return r }
        return CGRect(x:r.minX, y:band.start + r.minY * band.span,
                      width:r.width, height:r.height * band.span)
    }
    var panelCrop: CGRect {
        let base = baseCrop
        guard let panelFrame else { return base }
        let local = panelFrame.sample(CGRect(x:0,y:0,width:1,height:1))
        return CGRect(x:base.minX + local.minX * base.width, y:base.minY + local.minY * base.height,
                      width:local.width * base.width, height:local.height * base.height)
    }
    var baseCrop: CGRect {
        let w = CGFloat(inputW)/CGFloat(zoomH), h = CGFloat(contentHeight)/CGFloat(zoomV)
        return CGRect(x:(CGFloat(panH-1)*w-CGFloat(overlap.left))/CGFloat(inputW),
                      y:(CGFloat(panV-1)*h-CGFloat(overlap.top))/CGFloat(contentHeight),
                      width:(w+CGFloat(overlap.left+overlap.right))/CGFloat(inputW),
                      height:(h+CGFloat(overlap.top+overlap.bottom))/CGFloat(contentHeight))
    }
    func origin(_ i: Int) -> CGPoint {
        CGPoint(x:CGFloat(i%columns)/CGFloat(columns-1),y:CGFloat(i/columns)/CGFloat(rows-1))
    }
    func point(_ i: Int) -> CGPoint {
        let base = origin(i)
        return CGPoint(x:base.x+points[i].x/CGFloat(width), y:base.y+points[i].y/CGFloat(height))
    }
    mutating func resize(_ n: Int) {
        columns = n
        points = Array(repeating:.zero,count:columns*rows)
    }
    var valid: Bool {
        guard [inputW,inputH,width,height].allSatisfy({ (1...16384).contains($0) }),
              (1...15).contains(zoomH), (1...15).contains(zoomV),
              (1...zoomH).contains(panH), (1...zoomV).contains(panV),
              inputBand?.valid != false, wallFrame?.valid != false, panelFrame?.valid != false,
              overlap.values.allSatisfy({ abs($0) <= 1800 }), baseCrop.size.width > 0, baseCrop.size.height > 0,
              edge.values.enumerated().allSatisfy({ i,v in v == 0 || (50...(i < 2 ? 1920 : 1200)).contains(v) }),
              (mask.values+shift.values).allSatisfy({ (-100...500).contains($0) }),
              corner.values.allSatisfy({ abs($0) <= 4096 }),
              [brightness,contrast,hue,saturation,sharpness].allSatisfy({ (0...100).contains($0) }),
              (4...1024).contains(pitch), transition.within(90...300), blendGain.within(0...200),
              colorGain.within(0...200), colorOffset.within(-255...255),
              offsets.count == 9, offsets.allSatisfy({ $0.within(0...255) }),
              [2,3,5,9].contains(columns), points.count == columns*rows,
              points.allSatisfy({ abs($0.x) <= 600 && abs($0.y) <= 400 }) else { return false }
        for y in 0..<(rows-1) {
            for x in 0..<(columns-1) {
                let i = y*columns+x
                if !Panel.convex([point(i),point(i+1),point(i+columns),point(i+columns+1)]) { return false }
            }
        }
        return true
    }


    var vertices: [SIMD4<Float>] {
        let rect = crop
        var projection = Panel(crop:rect)
        if columns == 2 { projection.corners = (0..<4).map(point) }
        var result: [SIMD4<Float>] = []
        for y in 0..<(rows-1) {
            for x in 0..<(columns-1) {
                let i = y*columns+x
                for k in [i,i+1,i+columns,i+1,i+columns+1,i+columns] {
                    let uv = origin(k)
                    let (p,w) = columns == 2 ? projection.project(uv) : (point(k),CGFloat(1))
                    result.append(SIMD4(Float(p.x),Float(p.y),Float(rect.minX+uv.x*rect.width),Float(rect.minY+uv.y*rect.height)))
                    result.append(SIMD4(Float(uv.x),Float(uv.y),Float(w),0))
                }
            }
        }
        return result
    }

    var uniforms: [SIMD4<Float>] {
        let size = SIMD4<Float>(Float(width),Float(height),Float(pitch),1)
        let picture = SIMD4<Float>(Float(brightness-50)/100,Float(contrast)/50,Float(hue-50)*Float.pi/50,Float(saturation)/50)
        return [size,edge.scaled(width,height),shift.scaled(width,height),mask.scaled(width,height),
                transition.vector(100),blendGain.vector(100),colorGain.vector(100),colorOffset.vector(255,Float(sharpness-50)/50),
                corner.scaled(width,height),picture] + offsets.map { $0.vector(255) }
    }
}

extension Panel {
    static func geoThirds() -> [Panel] {
        thirds().enumerated().map { index, panel in
            var result = panel
            var parameters = GeoParameters()
            parameters.panH = index + 1
            result.geo = parameters
            return result
        }
    }

    // Older profiles used normalized crop and output rectangles. Keep the
    // original fields for round trips and convert on import only.
    func convertedGeo(index: Int, screen: WallProfile.Screen?) -> GeoParameters {
        var g = GeoParameters()
        if let screen, screen.width <= 16384, screen.height <= 16384 {
            g.width = screen.width
            g.height = screen.height
        }
        g.panH = index + 1
        func px(_ v: CGFloat, _ size: Int, _ limit: Double) -> Double {
            min(limit,max(-limit,GeoParameters.rounded(Double(v)*Double(size))))
        }
        if crop == CGRect(x:0,y:0,width:1,height:1) {
            g.zoomH = 1; g.panH = 1
        } else {
            g.panH = min(3,max(1,Int(crop.midX*3)+1))
            let base = g.crop
            g.overlap = GeoSides(left:px(base.minX-crop.minX,g.inputW,1800),
                                 right:px(crop.maxX-base.maxX,g.inputW,1800),
                                 top:px(base.minY-crop.minY,g.inputH,1800),
                                 bottom:px(crop.maxY-base.maxY,g.inputH,1800))
            if g.crop.size.width <= 0 || g.crop.size.height <= 0 { g.overlap = GeoSides() }
        }
        func edgeWidth(_ v:CGFloat) -> Double { v == 0 ? 0 : max(50,px(v,g.width,1920)) }
        g.edge = GeoSides(left:edgeWidth(left),right:edgeWidth(right))
        g.shift = GeoSides(left:px(maskLeft,g.width,500),right:px(maskRight,g.width,500),
                           top:px(maskTop,g.height,500),bottom:px(maskBottom,g.height,500))
        g.transition = GeoRGB(px(gamma,100,300))
        g.offsets[4] = GeoRGB(px(lift,255,255))
        g.colorGain.r = px(red*gain,100,200)
        g.colorGain.g = px(green*gain,100,200)
        g.colorGain.b = px(blue*gain,100,200)
        if mesh != Panel.grid { g.resize(3) }
        for i in g.points.indices {
            let origin = g.origin(i)
            let p = g.columns == 2 ? corners[i] : project(mesh[i]).0
            g.points[i] = CGPoint(x:px(output.minX+p.x*output.width-origin.x,g.width,600),
                                  y:px(output.minY+p.y*output.height-origin.y,g.height,400))
        }
        if !g.valid { g.resize(2) }
        return g
    }
}

enum GeoFit: String, CaseIterable {
    case height = "上下を収める"
    case inset = "高さ95%"
    case width = "左右を収める"
    case fit = "全体表示"
    case fill = "画面を埋める"
    case stretch = "縦横を合わせる"
}

extension GeoParameters {
    // For a horizontal wall, keep the full height inside the common vertical
    // area. Use the reference panel's pixel density at the blended seam.
    func fitted(_ mode: GeoFit, wall: [GeoParameters]?) -> GeoFraming? {
        var result: GeoFraming
        let bounds: CGRect
        let aspect: Double
        let local: CGRect?
        let pixelAspect = Double(inputW) / contentHeight * Double(height) / Double(width)
        if let wall {
            let crops = wall.map { $0.panelCrop }
            guard let left = crops.map({ $0.minX }).min(), let right = crops.map({ $0.maxX }).max(),
                  let top = crops.map({ $0.minY }).max(), let bottom = crops.map({ $0.maxY }).min(),
                  right > left, bottom > top || mode == .width else { return nil }
            bounds = CGRect(x:left,y:top,width:right-left,height:max(0,bottom-top))
            aspect = pixelAspect * panelCrop.width / panelCrop.height
            result = wallFrame ?? GeoFraming()
            local = nil
        } else {
            bounds = CGRect(x:0,y:0,width:1,height:1)
            aspect = pixelAspect
            result = panelFrame ?? GeoFraming()
            local = (wallFrame ?? GeoFraming()).sample(baseCrop)
        }
        var w = bounds.width, h = bounds.height
        if mode == .fit || mode == .fill {
            h = mode == .fit ? min(h,w/aspect) : max(h,w/aspect)
            w = h * aspect
        }
        if mode == .inset { h *= 0.95 }
        if mode != .height && mode != .inset {
            result.zoomX = w * (local?.width ?? 1) * 100
            result.x = local.map { w * ($0.midX - 0.5) } ?? (bounds.midX - 0.5)
        }
        if mode != .width {
            result.zoomY = h * (local?.height ?? 1) * 100
            result.y = local.map { h * ($0.midY - 0.5) } ?? (bounds.midY - 0.5)
        }
        return result.valid ? result : nil
    }
}

struct InputBand: Codable, Equatable {
    let start: Double
    let end: Double
    var span: Double { end - start }
    var valid: Bool { start >= 0 && end <= 1 && span >= 1.0 / 16384 }
}

// Input overlap is shared by two adjacent crops. Edge is measured in output pixels.
struct ThreeWallLayout {
    var width = 3840
    var height = 2160
    var top = 653
    var bottom = 653
    var seam = 357.0

    func applying(to panels: [Panel]) -> [Panel]? {
        guard panels.count == 3, (1...16384).contains(width), (1...16384).contains(height),
              (0..<height).contains(top), (0..<(height-top)).contains(bottom),
              seam >= 0, seam * 4 < Double(width) else { return nil }
        let slice = (Double(width) + 2 * seam) / 3
        let third = seam / 3
        var next = panels
        for i in next.indices {
            guard var g = next[i].geo else { return nil }
            g.inputW = width
            g.inputH = height
            g.inputBand = top == 0 && bottom == 0 ? nil :
                InputBand(start:Double(top)/Double(height),end:Double(height-bottom)/Double(height))
            g.zoomH = 3; g.zoomV = 1; g.panH = i+1; g.panV = 1
            g.wallFrame = nil; g.panelFrame = nil
            g.overlap = GeoSides(left:Double(i)*third, right:Double(2-i)*third)
            let feather = Double(g.width) * seam / slice
            g.edge = GeoSides(left:i == 0 ? 0 : feather, right:i == 2 ? 0 : feather)
            guard g.valid else { return nil }
            next[i].geo = g
        }
        return next
    }
}
