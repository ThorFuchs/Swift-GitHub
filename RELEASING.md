# Release process

Swift-GitHub uses semantic version tags without a `v` prefix. Never move,
delete or recreate a published tag, and never use `git push --tags`.

1. Prepare a pull request with the new version in `VERSION`,
   `Documentation/RELEASE-NOTES-<version>.md`, the changelog heading for the
   version and the README's installation example. The *Release graph* check
   reports a version range that shuts out another platform package.
2. Merge it once CI is green. **The merge publishes the release:** the workflow
   `release.yml` tags the merge commit and creates the GitHub release with the
   release notes. If the tag exists, it does nothing.
3. From a separate package, resolve the version through SwiftPM and build
   `GitHubAPI` and `GitHubWorkspace`.
