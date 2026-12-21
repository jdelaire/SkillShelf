import Foundation

extension OrganizePlan {
    public func excludingMoves(_ names: Set<String>) -> OrganizePlan {
        let included = moves.filter { !names.contains($0.entry.folderName) }
        return OrganizePlan(
            items: included, conflicts: conflicts, selectedResolutions: selectedResolutions,
            externalCount: externalCount, alreadyOrganizedCount: alreadyOrganizedCount
        )
    }
}
