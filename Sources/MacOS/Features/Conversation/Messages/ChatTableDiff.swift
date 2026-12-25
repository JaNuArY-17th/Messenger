import Foundation

enum ChatTableDiff {
    struct PrependPlan {
        let insertIndex: Int
        let insertedCount: Int
        let appendedCount: Int
        let reloadedIndices: IndexSet
    }

    struct AppendOrUpdatePlan {
        let removedIndices: IndexSet
        let insertedIndices: IndexSet
        let reloadedIndices: IndexSet
    }

    static func detectPrepend(oldRows: [ChatTableRow], newRows: [ChatTableRow]) -> PrependPlan? {
        guard oldRows.count >= 2, newRows.count > oldRows.count,
              case .historyHeader = oldRows[0],
              case .historyHeader = newRows[0] else { return nil }
        let oldFirstMsgID = oldRows[1].stableID
        guard let shiftIndex = newRows.firstIndex(where: { $0.stableID == oldFirstMsgID }),
              shiftIndex > 1 else { return nil }
        let insertedCount = shiftIndex - 1
        let oldTailCount = oldRows.count - 1
        guard shiftIndex + oldTailCount <= newRows.count else { return nil }
        // Verify all old rows appear in identical order after the prepended slice.
        for i in 1..<oldRows.count {
            if newRows[shiftIndex + i - 1].stableID != oldRows[i].stableID {
                return nil
            }
        }
        let appendedCount = newRows.count - (shiftIndex + oldTailCount)
        var reloaded = IndexSet()
        if newRows[0] != oldRows[0] {
            reloaded.insert(0)
        }
        for i in 1..<oldRows.count {
            let newIndex = shiftIndex + i - 1
            if newRows[newIndex] != oldRows[i] {
                reloaded.insert(newIndex)
            }
        }
        return PrependPlan(
            insertIndex: 1,
            insertedCount: insertedCount,
            appendedCount: appendedCount,
            reloadedIndices: reloaded
        )
    }

    static func isHighlightOnlyChange(_ old: ChatTableRow, _ new: ChatTableRow) -> Bool {
        guard case .message(let oid, let omsg, let ogrp, let ofirst, let ohl) = old,
              case .message(let nid, let nmsg, let ngrp, let nfirst, let nhl) = new else {
            return false
        }
        return oid == nid && omsg == nmsg && ogrp == ngrp && ofirst == nfirst && ohl != nhl
    }

    static func detectAppendOrInPlaceUpdate(oldRows: [ChatTableRow], newRows: [ChatTableRow]) -> AppendOrUpdatePlan? {
        let common = min(oldRows.count, newRows.count)
        guard common > 0 else { return nil }
        // Check if all IDs up to common (excluding optional trailing typing indicator) match.
        var matchEnd = 0
        while matchEnd < common && oldRows[matchEnd].stableID == newRows[matchEnd].stableID {
            matchEnd += 1
        }
        // Allow mismatch only at the very tail (e.g. typing indicator inserted/removed or new messages appended).
        let maxTailDiff = 4
        guard oldRows.count - matchEnd <= maxTailDiff else { return nil }

        var removed = IndexSet()
        if matchEnd < oldRows.count {
            removed.insert(integersIn: matchEnd..<oldRows.count)
        }
        var inserted = IndexSet()
        if matchEnd < newRows.count {
            inserted.insert(integersIn: matchEnd..<newRows.count)
        }
        var reloaded = IndexSet()
        for i in 0..<matchEnd where oldRows[i] != newRows[i] {
            reloaded.insert(i)
        }
        return AppendOrUpdatePlan(removedIndices: removed, insertedIndices: inserted, reloadedIndices: reloaded)
    }
}
