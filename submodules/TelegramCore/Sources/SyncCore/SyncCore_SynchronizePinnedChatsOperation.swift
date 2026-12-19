import Foundation
import Postbox

private struct PreviousPeerItemId: PostboxCoding {
    public let id: PinnedItemId
    
    public init(_ id: PinnedItemId) {
        self.id = id
    }
    
    public init(decoder: PostboxDecoder) {
        switch decoder.decodeInt32ForKey("_t", orElse: 0) {
            case 0:
                self.id = .peer(PeerId(decoder.decodeInt64ForKey("i", orElse: 0)))
            default:
                preconditionFailure()
        }
    }
    
    public func encode(_ encoder: PostboxEncoder) {
        switch self.id {
            case let .peer(peerId):
                encoder.encodeInt32(0, forKey: "_t")
                encoder.encodeInt64(peerId.toInt64(), forKey: "i")
        }
    }
}

public final class SynchronizePinnedChatsOperation: PostboxCoding {
    public let previousItemIds: [PinnedItemId]
    
    public init(previousItemIds: [PinnedItemId]) {
        self.previousItemIds = previousItemIds
    }
    
    public init(decoder: PostboxDecoder) {
        let wrappedIds: [PreviousPeerItemId] = decoder.decodeObjectArrayWithDecoderForKey("previousItemIds")
        self.previousItemIds = wrappedIds.map { $0.id }
    }
    
    public func encode(_ encoder: PostboxEncoder) {
        encoder.encodeObjectArray(self.previousItemIds.map(PreviousPeerItemId.init), forKey: "previousItemIds")
    }
}

// Only the ordinary pins participate in the operation log and server reconciliation.
// Local pins share the chat-list index so pagination and drag ordering see one list.
public struct LocalChatPins: Codable {
    fileprivate struct Entry: Codable {
        let peerId: Int64
        let position: Int
    }

    fileprivate var groups: [String: [Entry]] = [:]
    private static var key: ValueBoxKey {
        return applicationSpecificPreferencesKey(512)
    }

    public static func read(_ transaction: Transaction) -> LocalChatPins {
        return transaction.getPreferencesEntry(key: self.key)?.get(LocalChatPins.self) ?? LocalChatPins()
    }

    public func items(in groupId: PeerGroupId) -> Set<PinnedItemId> {
        return Set((self.groups[String(groupId.rawValue)] ?? []).map { .peer(PeerId($0.peerId)) })
    }

    public func remove(transaction: Transaction, groupId: PeerGroupId, peerId: PeerId) {
        let key = String(groupId.rawValue)
        guard let entries = self.groups[key], entries.contains(where: { $0.peerId == peerId.toInt64() }) else {
            return
        }
        var updated = self
        updated.groups[key] = entries.count == 1 ? nil : entries.filter { $0.peerId != peerId.toInt64() }
        transaction.setPreferencesEntry(key: Self.key, value: updated.groups.isEmpty ? nil : PreferencesEntry(updated))
    }

    public func store(transaction: Transaction, groupId: PeerGroupId, order: [PinnedItemId], local: Set<PinnedItemId>) {
        var updated = self
        let entries = order.enumerated().compactMap { index, item -> Entry? in
            guard local.contains(item), case let .peer(id) = item else {
                return nil
            }
            return Entry(peerId: id.toInt64(), position: index)
        }
        updated.groups[String(groupId.rawValue)] = entries.isEmpty ? nil : entries
        transaction.setPreferencesEntry(key: Self.key, value: updated.groups.isEmpty ? nil : PreferencesEntry(updated))
    }
}

public extension Transaction {
    func syncedPinnedItemIds(groupId: PeerGroupId) -> [PinnedItemId] {
        let local = LocalChatPins.read(self).items(in: groupId)
        return self.getPinnedItemIds(groupId: groupId).filter { !local.contains($0) }
    }

    func setSyncedPinnedItemIds(groupId: PeerGroupId, itemIds: [PinnedItemId]) {
        let pins = LocalChatPins.read(self)
        var order = itemIds
        let key = String(groupId.rawValue)
        if let entries = pins.groups[key] {
            var kept = Set<PinnedItemId>()
            for entry in entries {
                let id = PeerId(entry.peerId)
                guard order.count < Int(UInt16.max) - 1, !itemIds.contains(.peer(id)),
                      case let .ifHasMessagesOrOneOf(group, _, _) = self.getPeerChatListInclusion(id), group == groupId else {
                    continue
                }
                order.insert(.peer(id), at: max(0, min(entry.position, order.count)))
                kept.insert(.peer(id))
            }
            if kept.count != entries.count {
                pins.store(transaction: self, groupId: groupId, order: order, local: kept)
            }
        }
        self.setPinnedItemIds(groupId: groupId, itemIds: order)
    }
}

public func addSynchronizePinnedChatsOperation(transaction: Transaction, groupId: PeerGroupId) {
    let rawId: Int32 = groupId.rawValue
    var previousItemIds = transaction.syncedPinnedItemIds(groupId: groupId)
    var updateLocalIndex: Int32?
    
    transaction.operationLogEnumerateEntries(peerId: PeerId(namespace: PeerId.Namespace._internalFromInt32Value(0), id: PeerId.Id._internalFromInt64Value(Int64(rawId))), tag: OperationLogTags.SynchronizePinnedChats, { entry in
        updateLocalIndex = entry.tagLocalIndex
        if let contents = entry.contents as? SynchronizePinnedChatsOperation {
            previousItemIds = contents.previousItemIds
        }
        return false
    })
    let operationContents = SynchronizePinnedChatsOperation(previousItemIds: previousItemIds)
    if let updateLocalIndex = updateLocalIndex {
        let _ = transaction.operationLogRemoveEntry(peerId: PeerId(namespace: PeerId.Namespace._internalFromInt32Value(0), id: PeerId.Id._internalFromInt64Value(Int64(rawId))), tag: OperationLogTags.SynchronizePinnedChats, tagLocalIndex: updateLocalIndex)
    }
    transaction.operationLogAddEntry(peerId: PeerId(namespace: PeerId.Namespace._internalFromInt32Value(0), id: PeerId.Id._internalFromInt64Value(Int64(rawId))), tag: OperationLogTags.SynchronizePinnedChats, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: operationContents)
}

public func addSynchronizePinnedSavedChatsOperation(transaction: Transaction, accountPeerId: PeerId) {
    var previousItemIds = transaction.getPeerPinnedThreads(peerId: accountPeerId).map { PinnedItemId.peer(PeerId($0)) }
    var updateLocalIndex: Int32?
    
    transaction.operationLogEnumerateEntries(peerId: PeerId(namespace: PeerId.Namespace._internalFromInt32Value(0), id: PeerId.Id._internalFromInt64Value(0)), tag: OperationLogTags.SynchronizePinnedSavedChats, { entry in
        updateLocalIndex = entry.tagLocalIndex
        if let contents = entry.contents as? SynchronizePinnedChatsOperation {
            previousItemIds = contents.previousItemIds
        }
        return false
    })
    let operationContents = SynchronizePinnedChatsOperation(previousItemIds: previousItemIds)
    if let updateLocalIndex = updateLocalIndex {
        let _ = transaction.operationLogRemoveEntry(peerId: PeerId(namespace: PeerId.Namespace._internalFromInt32Value(0), id: PeerId.Id._internalFromInt64Value(0)), tag: OperationLogTags.SynchronizePinnedSavedChats, tagLocalIndex: updateLocalIndex)
    }
    transaction.operationLogAddEntry(peerId: PeerId(namespace: PeerId.Namespace._internalFromInt32Value(0), id: PeerId.Id._internalFromInt64Value(0)), tag: OperationLogTags.SynchronizePinnedSavedChats, tagLocalIndex: .automatic, tagMergedIndex: .automatic, contents: operationContents)
}
