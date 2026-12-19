// Generated from iCode Dive shared/rpc.ts and DeskDive desktop/geometry.rs
import Foundation
struct RpcRequest: Codable {
    var jsonrpc: String
    var id: Int
    var method: String
    var params: [String:String]?
}
struct RpcError: Codable {
    var code: Int
    var message: String
}
struct RpcResponse: Codable {
    var jsonrpc: String
    var id: Int
    var result: [String:String]?
    var error: RpcError?
}

// DeskDive NormPoint::to_pixel, inclusive bounds translated to Swift.
func axis(_ v: Double, _ size: Int) -> CGFloat {
    precondition((0...1).contains(v) && size > 0)
    return CGFloat((v * Double(size - 1)).rounded())
}
