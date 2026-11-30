# Standalone project discovery, also embedded in generated launchers. Keep this
# file independent of runtime modules, source-control CLIs, and server access.
function Resolve-UEToolSuiteProjectRoot {
  [CmdletBinding()]
  param(
    [string]$ExplicitRepoRoot,
    [string]$StartPath = (Get-Location).Path,
    [string]$InvocationName = 'Command'
  )

  if (-not [string]::IsNullOrWhiteSpace($ExplicitRepoRoot)) {
    $candidate = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ExplicitRepoRoot)
    if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
      throw "RepoRoot does not exist or is not a directory: $candidate"
    }
    return (Resolve-Path -LiteralPath $candidate).Path
  }

  $candidate = (Resolve-Path -LiteralPath $StartPath -ErrorAction Stop).Path
  if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
    throw "Project discovery requires a directory: $candidate"
  }
  while (-not [string]::IsNullOrWhiteSpace($candidate)) {
    $projects = @(Get-ChildItem -LiteralPath $candidate -Filter '*.uproject' -File)
    if ($projects.Count -gt 1) {
      throw "Multiple .uproject files found under '$candidate'. Pass -RepoRoot and select -UProjectPath explicitly."
    }
    if ($projects.Count -eq 1 -or (Test-Path -LiteralPath (Join-Path $candidate '.ue-tools/global-cli.json') -PathType Leaf)) {
      return $candidate
    }
    # A worktree's .git is a file. Stop at either form; never select an
    # unrelated enclosing project beyond a repository boundary.
    if (Test-Path -LiteralPath (Join-Path $candidate '.git')) {
      return $candidate
    }
    $parent = Split-Path -Path $candidate -Parent
    if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $candidate) { break }
    $candidate = $parent
  }
  throw "$InvocationName must be run from inside an Unreal project or git repository, or passed -RepoRoot."
}
