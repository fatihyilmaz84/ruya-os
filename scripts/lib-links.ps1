# Removing a folder that may hold junctions or symbolic links, without touching what they point to.
# Dot-sourced by worktree-done.ps1 and worktree-reuse.ps1.

# Removes one link (what Get-Item or Get-ChildItem returned for it), also a read-only one; what it points to stays.
function Remove-Link($Link) {
    try {
        [System.IO.File]::SetAttributes($Link.FullName, $Link.Attributes -band -bnot [IO.FileAttributes]::ReadOnly)
        if ($Link.PSIsContainer) { [System.IO.Directory]::Delete($Link.FullName, $false) } else { [System.IO.File]::Delete($Link.FullName) }
    } catch { throw "the link $($Link.FullName) cannot be removed, nothing after it was deleted: $_" }
}

# Removes every junction or symbolic link below $Dir as a link (Directory.Delete without recursion deletes
# the reparse point, not what it points to), so a recursive delete after it cannot follow one. It never looks
# inside a link: Get-ChildItem -Recurse would, and would then remove links in the folder linked to.
# Returns the paths of the links it removed. A link that cannot be removed ends the script: `git worktree remove
# --force` and other recursive deletes would follow it and delete the files it points to.
function Remove-Links([string]$Dir) {
    foreach ($e in @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue)) {
        if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Remove-Link $e
            $e.FullName
        }
        elseif ($e.PSIsContainer) { Remove-Links $e.FullName }
    }
}
