function Test-UEToolSuiteDispatcherHelpToken {
  [CmdletBinding()]
  param([string]$Token)

  if ([string]::IsNullOrWhiteSpace($Token)) {
    return $false
  }

  $normalized = $Token.Trim().ToLowerInvariant()
  return ($normalized -in @("help", "--help", "-help", "-h", "/?", "-?"))
}

function Get-UEToolSuiteDispatcherDomainStatus {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$RepoRoot)

  $moduleRoot = $PSScriptRoot
  return [ordered]@{
    docs = (Test-Path -LiteralPath (Join-Path $moduleRoot "UEToolSuite.Docs.psm1") -PathType Leaf)
    ai   = (Test-Path -LiteralPath (Join-Path $moduleRoot "UEToolSuite.AI.psm1") -PathType Leaf)
    art  = (Test-Path -LiteralPath (Join-Path $moduleRoot "UEToolSuite.Art.psm1") -PathType Leaf)
    init = (Test-Path -LiteralPath (Join-Path $moduleRoot "UEToolSuite.Init.psm1") -PathType Leaf)
    git  = (Test-Path -LiteralPath (Join-Path $moduleRoot "UEToolSuite.Git.psm1") -PathType Leaf)
    settings = (Test-Path -LiteralPath (Join-Path $moduleRoot "UEToolSuite.Settings.psm1") -PathType Leaf)
  }
}

function Get-UEToolSuiteDispatcherRootHelpText {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$RepoRoot)

  $status = Get-UEToolSuiteDispatcherDomainStatus -RepoRoot $RepoRoot
  $domainStateLines = @(
    "  docs     {0}" -f $(if ($status.docs) { "[installed]" } else { "[not installed]" })
    "  ai       {0}" -f $(if ($status.ai) { "[installed]" } else { "[not installed]" })
    "  art      {0}" -f $(if ($status.art) { "[installed]" } else { "[not installed]" })
    "  init     {0}" -f $(if ($status.init) { "[installed]" } else { "[not installed]" })
    "  git      {0}" -f $(if ($status.git) { "[installed]" } else { "[not installed]" })
    "  settings {0}" -f $(if ($status.settings) { "[installed]" } else { "[not installed]" })
  )

  return @(
    "UE Tool Suite dispatcher."
    "Usage:"
    "  ue-tools <command> [options]"
    "  ue <command> [options]"
    ""
    "Root commands:"
    "  help                    Show this help text."
    "  version                 Fetch and compare the latest published package version."
    "  update [--yes]          Update this project to the latest published release."
    "  build [sync options]    Run Unreal build/sync flow."
    "  settings <command>      Synchronize owned VS Code workspace settings."
    "  mp <command>            Run local manual multiplayer sessions."
    ""
    "Domain commands:"
    "  docs <args...>          Route to docs tooling."
    "  ai prompt <args...>     Build AI startup prompts."
    "  art <args...>           Run ArtSource tools."
    "  init <args...>          Run repo initialization."
    "  git <args...>           Run binary conflict helper tooling."
    "  p4 <command>            Inspect Perforce readiness and choose a pending changelist."
    ""
    "Installed domain status:"
  ) + $domainStateLines + @(
    ""
    "Examples:"
    "  ue-tools help"
    "  ue-tools version"
    "  ue-tools update"
    "  ue-tools build -DryRun"
    "  ue-tools settings sync -DryRun"
    "  ue-tools mp play -Map /Game/Maps/Arena -Network LAN"
    "  ue-tools docs help"
    "  ue-tools ai prompt -Task `"Investigate UnrealSync failures`" -IncludePrivate"
    "  ue-tools git status"
    ""
    "Notes:"
    "  - If the first token starts with '-' or '/', 'build' is assumed."
    "  - Optional domains stay discoverable and return install guidance when missing."
  )
}

function Get-UEToolSuiteDispatcherDomainHelpText {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$DomainName,
    [AllowNull()][string[]]$TopicArguments = @()
  )

  switch ($DomainName.ToLowerInvariant()) {
    "p4" { return @(Get-UEToolSuiteP4Help) }
    "build" {
      return @(
        "Usage: ue-tools build [UnrealSync options] | choices | show | use -Target <name> -Config <value>"
        "Values: run 'ue build choices' for this project's targets and configurations."
        "Selection: -Target/-Config override the private saved selection for one run."
        "Examples:"
        "  ue-tools build -DryRun"
        "  ue-tools build -NoBuild -NoRegen"
        "  ue-tools build choices"
        "  ue-tools build use -Target MyGameEditor -Config DebugGame"
        "  ue-tools build show"
        "  ue-tools build -Config Debug -Platform Win64"
        "Notes:"
        "  - Dispatcher always passes -Force to Unreal sync."
      )
    }
    "version" {
      return @(
        "Usage: ue version"
        "Fetch and compare the project's declared version with the latest stable published release."
      )
    }
    "update" {
      return @(
        "Usage: ue update [--yes]"
        "Fetch and install the latest stable published release into this project."
      )
    }
    "settings" {
      $settingsTopic = if ($null -ne $TopicArguments -and $TopicArguments.Count -gt 0) { [string]$TopicArguments[0] } else { "" }
      return @(Get-UEToolSuiteSettingsHelpText -Subcommand $settingsTopic)
    }
    "mp" {
      return @("Usage: ue mp play [-Map /Game/Maps/YourMap] [-Network LAN] [-UProjectPath path] [-WorkspacePath path] | summary [-Top N] [-LogDir path] | stop | logs")
    }
    "docs" {
      return @(
        "UE project docs automation."
        "Usage: ue-tools docs <docs command> [options]"
        "Examples:"
        "  ue-tools docs help"
        "  ue-tools docs new-page Workflow Daily-Flow -Title `"Daily Flow`""
      )
    }
    "ai" {
      return @(
        "AI startup prompt builder."
        "Usage: ue-tools ai prompt [options]"
        "Examples:"
        "  ue-tools ai prompt -Task `"Review coding standards docs`""
        "  ue-tools ai prompt -IncludePrivate -CopyToClipboard"
      )
    }
    "art" {
      return @(
        "Usage: ue-tools art [options]"
        "Examples:"
        "  ue-tools art"
        "  ue-tools art -RepoRoot C:\Path\To\Repo"
      )
    }
    "init" {
      return @(
        "Usage: ue-tools init [init options]"
        ""
        "Common options:"
        "  -RepoRoot <path>             Target repo root."
        "  -UProjectPath <path>         Explicit .uproject path when multiple exist."
        "  -WorkspacePath <path>        Explicit .code-workspace path."
        "  -SourceControlProvider <Auto|Git|Perforce> Select the project source-control provider."
        "  -SkipLfsPull                 Skip git lfs pull (Git projects only)."
        "  -SkipUnrealSync              Skip first-run ue-tools build."
        "  -SkipShellAliases            Skip profile alias registration."
        "  -SkipOptionalToolSetup       Skip optional docs setup."
        "  -SkipArtSourceTools          Skip ArtSource layout setup."
        "  -SkipDocsSetup               Skip docs setup workflow."
        "  -SkipDocsNpmInstall          Skip npm install in website/."
        "  -ForceDocsNpmInstall         Force npm install in website/."
        "  -SkipDocsBridgeInstall       Skip VS Code docs bridge install."
        "  -NoBuild                     Skip build phase when ue-tools build runs."
        "  -NoRegen                     Skip project-file regen phase when ue-tools build runs."
        "  -SkipSettingsSync            Explicitly skip workspace settings synchronization."
        "  -NonInteractive              Do not prompt; use safe defaults."
        "  -SkipIgnoredUntrack          Do not remove tracked files now ignored by .gitignore."
        "Examples:"
        "  ue-tools init -SkipUnrealSync -SkipOptionalToolSetup"
        "  ue-tools init -NonInteractive"
      )
    }
    "git" {
      return @(
        "Usage: ue-tools git <ours|theirs|status|sync|continue|abort|restart|help> [options]"
        "Examples:"
        "  ue-tools git status"
        "  ue-tools git ours `"**/*.uasset`""
      )
    }
    default {
      return @("Unknown help topic '$DomainName'. Run 'ue-tools help'.")
    }
  }
}

function Get-UEToolSuiteDispatcherDomainMissingMessage {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Domain,
    [Parameter(Mandatory)][string]$RequiredPath
  )

  return ("The '{0}' domain is not installed for this repo. Missing required path: {1}. Re-run the installer with this domain included." -f $Domain, $RequiredPath)
}

function Get-UEToolSuiteDispatcherTailArguments {
  [CmdletBinding()]
  param(
    [AllowNull()][string[]]$Values,
    [int]$Skip = 1
  )

  if ($null -eq $Values) {
    return @()
  }

  if ($Skip -lt 0) {
    $Skip = 0
  }

  [string[]]$tail = @($Values | Select-Object -Skip $Skip)
  return $tail
}

function Assert-UEToolSuiteDispatcherDomainInstalled {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [Parameter(Mandatory)][string]$Domain,
    [Parameter(Mandatory)][string]$RequiredRelativePath
  )

  $requiredPath = Join-Path $RepoRoot $RequiredRelativePath
  if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
    $runtimeRelativePath = $RequiredRelativePath -replace '^Scripts[\\/]+UETools[\\/]+', ''
    $runtimeCandidate = Join-Path $PSScriptRoot $runtimeRelativePath
    if (Test-Path -LiteralPath $runtimeCandidate -PathType Leaf) {
      return $runtimeCandidate
    }
  }
  if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
    throw (Get-UEToolSuiteDispatcherDomainMissingMessage -Domain $Domain -RequiredPath $requiredPath)
  }

  return $requiredPath
}

function Invoke-UEToolSuiteDispatcher {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [AllowNull()][string[]]$CommandArguments = @()
  )

  $normalizedArgs = New-Object System.Collections.Generic.List[string]
  foreach ($arg in @($CommandArguments)) {
    if ($null -eq $arg) { continue }
    $stringValue = [string]$arg
    if ([string]::IsNullOrWhiteSpace($stringValue)) { continue }
    $normalizedArgs.Add($stringValue) | Out-Null
  }
  $argsList = @($normalizedArgs.ToArray())

  if ($argsList.Count -eq 0) {
    @(Get-UEToolSuiteDispatcherRootHelpText -RepoRoot $RepoRoot) | Write-Output
    return
  }

  $command = [string]$argsList[0]
  [string[]]$remaining = if ($argsList.Count -gt 1) {
    [string[]](Get-UEToolSuiteDispatcherTailArguments -Values $argsList -Skip 1)
  }
  else {
    @()
  }

  if (Test-UEToolSuiteDispatcherHelpToken -Token $command) {
    if ($remaining.Count -gt 0) {
      $helpTopics = if ($remaining.Count -gt 1) {
        [string[]](Get-UEToolSuiteDispatcherTailArguments -Values $remaining -Skip 1)
      }
      else {
        @()
      }
      @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName ([string]$remaining[0]) -TopicArguments $helpTopics) | Write-Output
      return
    }

    @(Get-UEToolSuiteDispatcherRootHelpText -RepoRoot $RepoRoot) | Write-Output
    return
  }

  if ($command.StartsWith("-") -or $command.StartsWith("/")) {
    Invoke-UEToolSuiteUnrealBuild -RepoRoot $RepoRoot -CommandArguments $argsList
    return
  }

  switch ($command.Trim().ToLowerInvariant()) {
    "help" {
      if ($remaining.Count -gt 0) {
        $helpTopics = if ($remaining.Count -gt 1) {
          [string[]](Get-UEToolSuiteDispatcherTailArguments -Values $remaining -Skip 1)
        }
        else {
          @()
        }
        @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName ([string]$remaining[0]) -TopicArguments $helpTopics) | Write-Output
      }
      else {
        @(Get-UEToolSuiteDispatcherRootHelpText -RepoRoot $RepoRoot) | Write-Output
      }
      return
    }
    "build" {
      if ($remaining.Count -gt 0 -and ([string]$remaining[0]).ToLowerInvariant() -in @('choices','show','use')) {
        $subcommand = ([string]$remaining[0]).ToLowerInvariant()
        $tail = [string[]](Get-UEToolSuiteDispatcherTailArguments -Values $remaining -Skip 1)
        $params = ConvertTo-UEToolSuiteUnrealBuildParameters -RepoRoot $RepoRoot -CommandArguments $tail
        $allowed = if ($subcommand -eq 'use') { @('RepoRoot','UProjectPath','WorkspacePath','Target','Config') } else { @('RepoRoot','UProjectPath','WorkspacePath') }
        foreach ($key in @($params.Keys)) { if ($key -notin $allowed) { throw "Option -$key is not supported by 'ue build $subcommand'." } }
        switch ($subcommand) {
          'choices' {
            foreach ($choice in @(Get-UEToolSuiteBuildChoices -RepoRoot $params.RepoRoot -UProjectPath $params.UProjectPath -WorkspacePath $params.WorkspacePath)) { "{0}: {1}" -f $choice.Target, ($choice.Configurations -join ', ') }
          }
          'show' {
            $resolved = Resolve-UEToolSuiteBuildSelection -RepoRoot $params.RepoRoot -UProjectPath $params.UProjectPath -WorkspacePath $params.WorkspacePath -UseSaved
            "Build selection: $($resolved.Target) $($resolved.Platform) $($resolved.Config)"
            if ($resolved.Saved) { 'Source: project-local saved selection' } else { 'Source: default' }
          }
          'use' {
            if (-not $params.Target -and -not $params.Config) { throw "Pass -Target and/or -Config. Run 'ue build choices' to see valid values." }
            $resolved = Set-UEToolSuiteBuildSelection -RepoRoot $params.RepoRoot -UProjectPath $params.UProjectPath -WorkspacePath $params.WorkspacePath -Target $params.Target -Config $params.Config
            "Saved build selection: $($resolved.Target) $($resolved.Platform) $($resolved.Config)"
          }
        }
        return
      }
      foreach ($arg in @($remaining)) {
        if (Test-UEToolSuiteDispatcherHelpToken -Token $arg) {
          @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "build") | Write-Output
          return
        }
      }

      Invoke-UEToolSuiteUnrealBuild -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "version" {
      if ($remaining.Count -gt 0) {
        if (Test-UEToolSuiteDispatcherHelpToken -Token ([string]$remaining[0])) {
          @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "version") | Write-Output
          return
        }
        throw "The version command does not accept options. Usage: ue version"
      }
      Invoke-UEToolSuiteVersionCommand -RepoRoot $RepoRoot
      return
    }
    "update" {
      foreach ($arg in @($remaining)) {
        if (Test-UEToolSuiteDispatcherHelpToken -Token $arg) {
          @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "update") | Write-Output
          return
        }
      }
      Invoke-UEToolSuiteUpdateCommand -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "settings" {
      Invoke-UEToolSuiteSettingsCommand -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "mp" {
      Invoke-UEToolSuiteMpCommand -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "docs" {
      Invoke-UEToolSuiteDocsCommand -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "ai" {
      if ($remaining.Count -eq 0) {
        @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "ai") | Write-Output
        return
      }

      $aiSubcommand = [string]$remaining[0]
      [string[]]$aiRemaining = if ($remaining.Count -gt 1) {
        [string[]](Get-UEToolSuiteDispatcherTailArguments -Values $remaining -Skip 1)
      }
      else {
        @()
      }

      if (Test-UEToolSuiteDispatcherHelpToken -Token $aiSubcommand) {
        @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "ai") | Write-Output
        return
      }

      if ($aiSubcommand.StartsWith("-") -or $aiSubcommand.StartsWith("/")) {
        Invoke-UEToolSuiteAIPromptCommand -RepoRoot $RepoRoot -CommandArguments $remaining
        return
      }

      switch ($aiSubcommand.Trim().ToLowerInvariant()) {
        "prompt" {
          foreach ($arg in @($aiRemaining)) {
            if (Test-UEToolSuiteDispatcherHelpToken -Token $arg) {
              @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "ai") | Write-Output
              return
            }
          }

          Invoke-UEToolSuiteAIPromptCommand -RepoRoot $RepoRoot -CommandArguments $aiRemaining
          return
        }
        default {
          throw "Unknown ai subcommand '$aiSubcommand'. Run 'ue-tools help ai'."
        }
      }
    }
    "art" {
      foreach ($arg in @($remaining)) {
        if (Test-UEToolSuiteDispatcherHelpToken -Token $arg) {
          @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "art") | Write-Output
          return
        }
      }

      Invoke-UEToolSuiteArtCommand -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "init" {
      foreach ($arg in @($remaining)) {
        if (Test-UEToolSuiteDispatcherHelpToken -Token $arg) {
          @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "init") | Write-Output
          return
        }
      }

      Invoke-UEToolSuiteInitCommand -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "p4" {
      Invoke-UEToolSuiteP4Command -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    "git" {
      foreach ($arg in @($remaining)) {
        if (Test-UEToolSuiteDispatcherHelpToken -Token $arg) {
          @(Get-UEToolSuiteDispatcherDomainHelpText -DomainName "git") | Write-Output
          return
        }
      }

      Invoke-UEToolSuiteGitCommand -RepoRoot $RepoRoot -CommandArguments $remaining
      return
    }
    default {
      throw "Unknown ue-tools command '$command'. Run 'ue-tools help'."
    }
  }
}

Export-ModuleMember -Function `
  Test-UEToolSuiteDispatcherHelpToken, `
  Get-UEToolSuiteDispatcherDomainStatus, `
  Get-UEToolSuiteDispatcherRootHelpText, `
  Get-UEToolSuiteDispatcherDomainHelpText, `
  Get-UEToolSuiteDispatcherDomainMissingMessage, `
  Get-UEToolSuiteDispatcherTailArguments, `
  Assert-UEToolSuiteDispatcherDomainInstalled, `
  Invoke-UEToolSuiteDispatcher
