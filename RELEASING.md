# Release process

Swift-GitHub uses semantic version tags without a `v` prefix. Never move,
delete or recreate a published tag, and never use `git push --tags`.

1. Prepare a pull request with `Documentation/RELEASE-NOTES-<version>.md`,
   the changelog heading for the version and the README's installation
   example. Merge it once CI is green.
2. Fetch and check the commit to tag:

   ```bash
   VERSION=0.1.0
   git fetch origin --tags && git switch main && git pull --ff-only
   SHA=$(git rev-parse origin/main)
   git log -1 --oneline "$SHA"                          # the release PR's merge
   git show "$SHA:CHANGELOG.md" | grep -n "^## $VERSION$"   # must print the heading
   gh api "repos/ThorFuchs/Swift-GitHub/commits/$SHA/check-runs" \
     --jq '.check_runs[] | "\(.status)\t\(.conclusion)\t\(.name)"'   # all success
   git ls-remote --tags origin "$VERSION"                # must print nothing
   ```

3. Tag, push only that tag, and publish the release:

   ```bash
   git tag -a "$VERSION" -m "Swift-GitHub $VERSION" "$SHA"
   git push origin "refs/tags/$VERSION"
   gh release create "$VERSION" --verify-tag --title "Swift-GitHub $VERSION" \
     --notes-file "Documentation/RELEASE-NOTES-$VERSION.md"
   ```

4. From a separate package, resolve the version through SwiftPM and build
   `GitHubAPI` and `GitHubWorkspace`.
