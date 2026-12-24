# Swift-GitHub 0.2.1

This release accepts Swift-JSON 2, so an app can use Swift-GitHub together
with packages that need it, such as Swift-Diagram-Engine 0.7.

- **Swift-JSON 1 or 2.** The requirement is `"1.12.0"..<"3.0.0"`. No public
  API names a Swift-JSON type, so the app decides which version it uses.
- **Cancellation.** Swift-JSON 2 reports a cancelled task with its own error.
  A cancelled request keeps throwing `CancellationError`.

No public API changes. Platforms and the other requirements are the same as in
0.2.0.
