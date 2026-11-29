import Foundation

/// Fetches the manifest of required weights & tokenizer files for an MLX Hugging Face repo
/// at a pinned immutable commit revision.
enum HuggingFaceRepoClient {
    struct RepoFile: Sendable, Equatable {
        let relativePath: String
        let url: URL
        let size: Int64
        let sha256: String?
        let gitBlobSHA1: String?
    }

    private struct APIResponse: Decodable {
        struct Sibling: Decodable {
            struct LFS: Decodable {
                let sha256: String?
                let size: Int64?
            }
            let rfilename: String
            let size: Int64?
            let blobId: String?
            let lfs: LFS?
        }
        let siblings: [Sibling]
    }

    static func isCommitSHA(_ revision: String) -> Bool {
        revision.count == 40 && revision.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
        }
    }

    static func shouldDownload(filename: String) -> Bool {
        let lower = filename.lowercased()
        if lower.hasPrefix(".") || lower.contains("/.") { return false }
        if lower == "readme.md" || lower == "license" || lower.hasSuffix(".md") { return false }
        let allowedExtensions = ["safetensors", "json", "txt", "jinja", "tiktoken", "model", "spm"]
        if let ext = lower.split(separator: ".").last.map(String.init), allowedExtensions.contains(ext) {
            return true
        }
        return false
    }

    static func listRequiredFiles(
        repoID: String,
        revision: String,
        configuration: URLSessionConfiguration
    ) async throws -> [RepoFile] {
        guard !revision.isEmpty,
              !revision.contains("/"),
              !revision.contains("?"),
              !revision.contains("#"),
              let apiURL = URL(string: "https://huggingface.co/api/models/\(repoID)/revision/\(revision)?blobs=true") else {
            throw NSError(
                domain: "Frazia.HuggingFace",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid repository reference: \(repoID)@\(revision)"]
            )
        }
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 30
        if let token = ProcessInfo.processInfo.environment["HF_TOKEN"], !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(
                domain: "Frazia.HuggingFace",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Model download failed (HTTP \(code)). Please try again.")]
            )
        }
        let decoded = try JSONDecoder().decode(APIResponse.self, from: data)
        var result: [RepoFile] = []
        for sibling in decoded.siblings where shouldDownload(filename: sibling.rfilename) {
            let encoded = sibling.rfilename
                .split(separator: "/")
                .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            guard let url = URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(encoded)") else { continue }
            result.append(RepoFile(
                relativePath: sibling.rfilename,
                url: url,
                size: sibling.lfs?.size ?? sibling.size ?? 0,
                sha256: sibling.lfs?.sha256,
                // For LFS files, `blobId` hashes the LFS pointer file rather than the payload;
                // use `sha256` for LFS weights and Git blob SHA-1 (`blobId`) for non-LFS configs/tokenizers.
                gitBlobSHA1: sibling.lfs == nil ? sibling.blobId : nil
            ))
        }
        guard result.contains(where: { $0.relativePath == "config.json" }),
              result.contains(where: { $0.relativePath.hasSuffix(".safetensors") }) else {
            throw NSError(
                domain: "Frazia.HuggingFace",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "The model repository is missing required weight files.")]
            )
        }
        return result
    }
}
