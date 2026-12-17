import Foundation

// Only numeric status IDs can become links. Public news never changes rates or account data.
struct TiboPost: Codable, Identifiable, Equatable {
    let id:String
    let summary:String
    let published:Int
    var link:URL { URL(string:"https://x.com/thsottiaux/status/"+id)! }
    var valid:Bool {
        id.range(of:"^[0-9]{15,21}$",options:.regularExpression) != nil &&
        (1...240).contains(summary.count) && published > 0 &&
        summary.rangeOfCharacter(from:.controlCharacters) == nil
    }
    static func read(_ data:Data) throws -> [TiboPost] {
        let rows = try JSONDecoder().decode([TiboPost].self,from:data)
        var seen = Set<String>()
        return rows.filter { $0.valid && seen.insert($0.id).inserted }
            .sorted { $0.published > $1.published }
    }
}
