# The packages image of a script that tests in podman: named by the hash of its Containerfile, so it is built once and
# again only when that text changes; older images of the name are dropped. Dot-source it.
#   podman_image <name> <containerfile text> <empty context folder> <build log> [--cold]
# Sets $imgtag, and $image to `cached` or `built`. Nonzero when the build failed: the log says why.
podman_image() {
    imgtag="$1:$(printf '%s' "$2" | sha256sum | cut -c1-12)"
    if [ "${5:-}" = "--cold" ]; then podman rmi -f "$imgtag" >/dev/null 2>&1; fi
    image=cached
    if podman image exists "$imgtag"; then return 0; fi
    image=built
    podman images --format '{{.Repository}}:{{.Tag}}' | grep "^localhost/$1:" | xargs -r podman rmi -f >/dev/null 2>&1
    printf '%s\n' "$2" | podman build -t "$imgtag" -f - "$3" >"$4" 2>&1
}
