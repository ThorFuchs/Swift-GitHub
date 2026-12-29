// SPDX-License-Identifier: Apache-2.0
// Lists a public repository's issues and milestones. It only reads.
// Usage: swift run IssueReader OWNER REPOSITORY [MILESTONE-NUMBER]
import Foundation
import GitHubAPI

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("Usage: IssueReader OWNER REPOSITORY [MILESTONE-NUMBER]")
    exit(2)
}
let (owner, repository) = (arguments[1], arguments[2])
let client = GitHubClient(token: nil)

do {
    var issueCount = 0
    var pullRequestCount = 0
    var issuePage: GitHubPage<GitHubIssue>? = try await client.issues(owner: owner, repository: repository, state: .all)
    while let page = issuePage {
        for issue in page.items {
            if issue.isPullRequest {
                pullRequestCount += 1
                continue
            }
            issueCount += 1
            let milestone = issue.milestone.map { "milestone \($0.number)" } ?? "no milestone"
            print("#\(issue.number) [\(issue.state)] \(issue.title) · \(milestone)")
        }
        issuePage = try await client.nextPage(after: page)
    }

    var milestonePage: GitHubPage<GitHubMilestone>? = try await client.milestones(
        owner: owner, repository: repository, state: .all
    )
    while let page = milestonePage {
        for milestone in page.items {
            print("Milestone \(milestone.number) [\(milestone.state)] \(milestone.title)")
        }
        milestonePage = try await client.nextPage(after: page)
    }

    if arguments.count > 3, let number = Int(arguments[3]) {
        let milestone = try await client.milestone(owner: owner, repository: repository, number: number)
        print("Looked up \(milestone.number): \(milestone.openIssueCount) open, \(milestone.closedIssueCount) closed")
    }
    print("Complete: \(issueCount) issues, \(pullRequestCount) pull requests")
} catch {
    print("Incomplete: \(error)")
    exit(1)
}
