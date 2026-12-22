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
    var crop: CGRect {
        let w = CGFloat(inputW)/CGFloat(zoomH), h = CGFloat(inputH)/CGFloat(zoomV)
        return CGRect(x:(CGFloat(panH-1)*w-CGFloat(overlap.left))/CGFloat(inputW),
                      y:(CGFloat(panV-1)*h-CGFloat(overlap.top))/CGFloat(inputH),
                      width:(w+CGFloat(overlap.left+overlap.right))/CGFloat(inputW),
                      height:(h+CGFloat(overlap.top+overlap.bottom))/CGFloat(inputH))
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
              overlap.values.allSatisfy({ abs($0) <= 1800 }), crop.size.width > 0, crop.size.height > 0,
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
