import Foundation
import OrigamiDomain

extension Origamist {
    /// Relie le projet à un dépôt Git (ou retire le lien avec `nil`).
    public func setGitLink(_ link: GitLink?, for sheet: Sheet) throws {
        try portfolio.withTransaction {
            try portfolio.setGitLink(link, sheetID: sheet.id)
            try audit(link == nil ? "git.unlink" : "git.link", sheet: sheet,
                      link.map { ["repository": $0.repository, "file": $0.file] } ?? [:])
        }
    }

    public func gitLink(of sheet: Sheet) throws -> GitLink? {
        try portfolio.gitLink(sheetID: sheet.id)
    }
}
