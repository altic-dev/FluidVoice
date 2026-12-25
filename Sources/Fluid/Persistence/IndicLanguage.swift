import Foundation

/// Match FV-iOS's Indian dictation routes. English keeps its existing speech models.
nonisolated enum IndicLanguage: String, CaseIterable, Codable {
    case assamese = "as"
    case bengali = "bn"
    case bhili = "bhb"
    case bhojpuri = "bho"
    case bodo = "brx"
    case chhattisgarhi = "hne"
    case dogri = "doi"
    case gujarati = "gu"
    case haryanvi = "bgc"
    case hindi = "hi"
    case kannada = "kn"
    case kashmiri = "ks"
    case konkani = "kok"
    case maithili = "mai"
    case malayalam = "ml"
    case manipuri = "mni"
    case marathi = "mr"
    case nepali = "ne"
    case odia = "or"
    case punjabi = "pa"
    case sanskrit = "sa"
    case santali = "sat"
    case sindhi = "sd"
    case tamil = "ta"
    case telugu = "te"
    case urdu = "ur"
}

nonisolated enum IndicScript: String, CaseIterable, Codable {
    case native, mixed, romanized

    var title: String {
        switch self {
        case .native: "Native"
        case .mixed: "Mixed"
        case .romanized: "Roman"
        }
    }
}
