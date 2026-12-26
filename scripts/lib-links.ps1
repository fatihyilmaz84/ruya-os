# Removing a folder that may hold junctions or symbolic links, without touching what they point to.
# Dot-sourced by worktree-done.ps1 and worktree-reuse.ps1.

# Removes every junction or symbolic link below $Dir as a link (Directory.Delete without recursion deletes
# the reparse point, not what it points to), so a recursive delete after it cannot follow one. It never looks
# inside a link: Get-ChildItem -Recurse would, and would then remove links in the folder linked to.
# Returns the paths of the links it removed.
function Remove-Links([string]$Dir) {
    foreach ($e in @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction SilentlyContinue)) {
        if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($e.PSIsContainer) { [System.IO.Directory]::Delete($e.FullName, $false) } else { [System.IO.File]::Delete($e.FullName) }
            $e.FullName
        }
        elseif ($e.PSIsContainer) { Remove-Links $e.FullName }
    }
}
