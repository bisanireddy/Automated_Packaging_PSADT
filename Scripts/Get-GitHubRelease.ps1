function Get-GitHubRelease {
  <#
    .SYNOPSIS
      Gets the latest or a specific release of a given GitHub repository.
      Used by Get-AppVersions.ps1 as a third source for GitHub-hosted apps
      (after Evergreen and NeverGreen).

    .EXAMPLE
      Get-GitHubRelease -Owner 'cloudflare' -Name 'cloudflared'
      Get-GitHubRelease -Owner 'jgm' -Name 'pandoc' -TagName 'v3.1.11'

    .NOTES
      Original source: https://github.com/bisanireddy/ChocolateyPackages/blob/master/scripts/Get-GitHubRelease.ps1
      Integrated into Automated PSADT Packaging Pipeline.
      Set GITHUB_API_KEY env var or pass -Token to avoid GitHub rate limiting.
  #>
  [CmdletBinding()]
  param(
    # Repository owner
    [Parameter(Mandatory, Position = 0)]
    [string]$Owner,

    # Repository name
    [Parameter(Mandatory, Position = 1)]
    [string]$Name,

    # The Name of the tag to get the release for. Defaults to the latest release.
    [string]$TagName,

    # GitHub token — reduces rate-limiting or accesses private repos (needs repo scope)
    [string]$Token = "$($env:GITHUB_API_KEY)"
  )
  end {
    $apiUrl = "https://api.github.com/repos/$Owner/$Name/releases/latest"

    if ($TagName) {
      $apiUrl = "https://api.github.com/repos/$Owner/$Name/releases/tags/$TagName"
    }

    $Request = @{
      Uri = $apiUrl
    }

    if (-not [string]::IsNullOrEmpty($Token)) {
      $Request.Headers = @{
        Accept        = 'application/vnd.github+json'
        Authorization = "Bearer $($Token)"
      }
    }

    Invoke-RestMethod @Request
  }
}
