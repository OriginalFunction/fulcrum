import Foundation

/// A starter `Tiltfile`, written into a directory the user picks from the
/// welcome window's "New Tiltfile…" button.
///
/// Deliberately just that — a starting point handed off to whatever editor
/// the user already lives in, not the first piece of an in-app editor. A
/// Tiltfile is Starlark; a real editor means a lexer, a theme, incremental
/// highlighting, undo, find, and reconciling saves against the same file the
/// user's real editor also has open. None of that is in scope here, and
/// nothing in this type should grow toward it. Its whole job is: write one
/// file, once, and never silently destroy a Tiltfile that's already there.
public enum TiltfileTemplate {
    /// Why `write(to:)` didn't write anything.
    public enum WriteError: Error, Equatable {
        /// `directory` already has a `Tiltfile`. Silently overwriting it
        /// would destroy whatever the user already put there — the load-
        /// bearing behaviour of this type. The caller (`NewTiltfileCommand`,
        /// in the app target) is responsible for telling the user which
        /// file already exists rather than failing quietly.
        case alreadyExists
    }

    /// The starter file's exact contents. Exposed so a test can assert on
    /// what `write(to:)` writes without reading the file it just wrote back
    /// off disk to find out.
    ///
    /// Deliberately minimal: a header naming the file and pointing at
    /// tilt's own docs, plus two directives commented out to show the shape
    /// of a Tiltfile (`docker_build`, `k8s_yaml`) without inventing a
    /// resource this project doesn't have — `'my-image'` and
    /// `'deploy.yaml'` are placeholders, not a guess at what this project
    /// actually builds or deploys.
    public static let body = """
    # Tiltfile
    #
    # tilt watches this file and uses it to build, deploy, and monitor this
    # project. Docs and the full API reference: https://docs.tilt.dev/api.html
    #
    # A typical Tiltfile builds an image and applies Kubernetes YAML for it,
    # then watches both for changes. Uncomment and adapt once you know what
    # this project needs:
    #
    # docker_build('my-image', '.')
    # k8s_yaml('deploy.yaml')

    """

    /// Writes `body` into `directory` as `Tiltfile` and returns its URL.
    ///
    /// Throws `WriteError.alreadyExists` rather than overwriting a file
    /// already there — see that case's own doc comment.
    ///
    /// Not atomic against a writer racing between the existence check and
    /// the write below. This is a single UI action a user takes once, from
    /// a directory picker, not a path anything else in this app writes to
    /// concurrently, so that race is not a real risk here.
    @discardableResult
    public static func write(to directory: URL) throws -> URL {
        let path = directory.appending(path: "Tiltfile")
        guard !FileManager.default.fileExists(atPath: path.path) else {
            throw WriteError.alreadyExists
        }
        try body.write(to: path, atomically: true, encoding: .utf8)
        return path
    }
}
