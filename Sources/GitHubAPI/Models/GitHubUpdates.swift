// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// What an update does to a field that can also be empty.
public enum GitHubFieldUpdate<Value: Hashable & Sendable>: Hashable, Sendable {
    /// Leaves the field out of the request, so it keeps its value.
    case unchanged
    /// Sets the field.
    case set(Value)
    /// Empties the field with an explicit JSON `null`.
    case clear
}

extension KeyedEncodingContainer {
    mutating func encodeUpdate<Value: Encodable>(_ update: GitHubFieldUpdate<Value>, forKey key: Key) throws {
        switch update {
        case .unchanged: break
        case .set(let value): try encode(value, forKey: key)
        case .clear: try encodeNil(forKey: key)
        }
    }
}

/// The fields to change with ``GitHubClient/updateIssue(owner:repository:number:_:)``.
///
/// Only the fields you set are sent; GitHub keeps the others.
///
/// ```swift
/// GitHubIssueUpdate(state: .open)              // reopen
/// GitHubIssueUpdate(milestone: .set(4))        // move to milestone number 4
/// GitHubIssueUpdate(milestone: .clear)         // remove from its milestone
/// ```
public struct GitHubIssueUpdate: Hashable, Sendable {
    /// The new title, or `nil` to keep it.
    public var title: String?
    /// What happens to the text.
    public var body: GitHubFieldUpdate<String>
    /// The new state, or `nil` to keep it.
    public var state: GitHubItemState?
    /// What happens to the milestone, given by its number.
    public var milestone: GitHubFieldUpdate<Int>

    /// Creates an update.
    ///
    /// - Parameters:
    ///   - title: The new title, or `nil` to keep it.
    ///   - body: What happens to the text.
    ///   - state: The new state, or `nil` to keep it.
    ///   - milestone: What happens to the milestone, given by its
    ///     ``GitHubMilestoneReference/number``.
    public init(
        title: String? = nil,
        body: GitHubFieldUpdate<String> = .unchanged,
        state: GitHubItemState? = nil,
        milestone: GitHubFieldUpdate<Int> = .unchanged
    ) {
        self.title = title
        self.body = body
        self.state = state
        self.milestone = milestone
    }
}

/// The fields to change with ``GitHubClient/updateMilestone(owner:repository:number:_:)``.
///
/// Only the fields you set are sent; GitHub keeps the others. The REST API
/// doesn't document a way to remove a due date, so there's none here. An
/// empty string empties the description.
public struct GitHubMilestoneUpdate: Hashable, Sendable {
    /// The new title, or `nil` to keep it.
    public var title: String?
    /// The new description, or `nil` to keep it.
    public var description: String?
    /// The new state, or `nil` to keep it.
    public var state: GitHubItemState?
    /// The new due date, or `nil` to keep it.
    public var dueOn: Date?

    /// Creates an update.
    ///
    /// - Parameters:
    ///   - title: The new title, or `nil` to keep it.
    ///   - description: The new description, or `nil` to keep it.
    ///   - state: The new state, or `nil` to keep it.
    ///   - dueOn: The new due date, or `nil` to keep it. It's sent in UTC
    ///     with whole seconds.
    public init(title: String? = nil, description: String? = nil, state: GitHubItemState? = nil, dueOn: Date? = nil) {
        self.title = title
        self.description = description
        self.state = state
        self.dueOn = dueOn
    }
}
