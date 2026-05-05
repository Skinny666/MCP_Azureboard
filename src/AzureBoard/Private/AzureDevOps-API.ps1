
Set-StrictMode -Version Latest

$script:ADO_DEFAULT_API_VERSION = "7.1"
$script:ADOConfigCache = $null

function Get-ADOConfig {
    param(
        [switch]$Refresh
    )

    if ($Refresh -or $null -eq $script:ADOConfigCache) {
        $org = if ($env:ADO_ORG) { $env:ADO_ORG.TrimEnd("/") } else { $null }
        $project = if ($env:ADO_PROJECT) { $env:ADO_PROJECT } else { $null }
        $pat = if ($env:ADO_PAT) { $env:ADO_PAT } else { $null }
        $apiVersion = if ($env:ADO_API_VERSION) { $env:ADO_API_VERSION } else { $script:ADO_DEFAULT_API_VERSION }

        if ([string]::IsNullOrWhiteSpace($org)) {
            throw "ADO_ORG nao foi configurado. Defina a variavel de ambiente ou carregue config/local.ps1."
        }

        if ([string]::IsNullOrWhiteSpace($project)) {
            throw "ADO_PROJECT nao foi configurado. Defina a variavel de ambiente ou carregue config/local.ps1."
        }

        if ([string]::IsNullOrWhiteSpace($pat)) {
            throw "ADO_PAT nao foi configurado. Defina a variavel de ambiente ADO_PAT ou carregue config/local.ps1."
        }

        $b64 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat"))
        $script:ADOConfigCache = [PSCustomObject]@{
            Org             = $org
            Project         = $project
            ApiVersion      = $apiVersion
            Headers         = @{
                Authorization  = "Basic $b64"
                "Content-Type" = "application/json"
            }
            JsonPatchHeaders = @{
                Authorization  = "Basic $b64"
                "Content-Type" = "application/json-patch+json"
            }
        }
    }

    return $script:ADOConfigCache
}

function New-ADORequestUrl {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [switch]$Project,
        [string]$ApiVersionOverride
    )

    $cfg = Get-ADOConfig
    $base = if ($Project) {
        "$($cfg.Org)/$([uri]::EscapeDataString($cfg.Project))"
    } else {
        $cfg.Org
    }

    $separator = if ($Path -match "\?") { "&" } else { "?" }
    $apiVersion = if ($ApiVersionOverride) { $ApiVersionOverride } else { $cfg.ApiVersion }
    return "$base$Path$separator" + "api-version=$apiVersion"
}

function Invoke-ADO {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [ValidateSet("GET", "POST", "PATCH", "PUT", "DELETE")]
        [string]$Method = "GET",
        [object]$Body,
        [switch]$Project,
        [string]$ContentType = "application/json",
        [hashtable]$Headers,
        [switch]$RawBody,
        [int]$MaxRetries = 2,
        [string]$ApiVersionOverride
    )

    $cfg = Get-ADOConfig
    $url = New-ADORequestUrl -Path $Path -Project:$Project -ApiVersionOverride $ApiVersionOverride
    $requestHeaders = if ($Headers) {
        $Headers
    } elseif ($ContentType -eq "application/json-patch+json") {
        $cfg.JsonPatchHeaders
    } else {
        $cfg.Headers
    }

    $params = @{
        Uri     = $url
        Method  = $Method
        Headers = $requestHeaders
    }

    if ($PSBoundParameters.ContainsKey("Body")) {
        if ($RawBody -or $Body -is [string]) {
            $params.Body = $Body
        } else {
            $params.Body = ConvertTo-Json -InputObject $Body -Depth 20 -Compress
        }
    }

    $attempt = 0
    do {
        try {
            return Invoke-RestMethod @params
        } catch {
            $attempt++
            if ($attempt -gt $MaxRetries) {
                throw
            }

            $response = $_.Exception.Response
            $statusCode = if ($response) { [int]$response.StatusCode } else { 0 }
            if ($statusCode -ne 429 -and ($statusCode -lt 500 -or $statusCode -ge 600)) {
                throw
            }

            Start-Sleep -Seconds ([Math]::Min($attempt * 2, 10))
        }
    } while ($true)
}

function Search-ADOWorkItems {
    param(
        [string]$Wiql = "SELECT [System.Id],[System.Title],[System.State] FROM WorkItems WHERE [System.TeamProject] = '$(Get-ADOConfig | Select-Object -ExpandProperty Project)' ORDER BY [System.ChangedDate] DESC"
    )

    return (Invoke-ADO -Path "/_apis/wit/wiql" -Method POST -Project -Body @{ query = $Wiql }).workItems
}

function Search-ADOWorkItemIds {
    param(
        [Parameter(Mandatory)]
        [string]$Wiql
    )

    $items = @(Search-ADOWorkItems -Wiql $Wiql)
    if ($items.Count -eq 0) {
        return @()
    }

    return @($items | ForEach-Object { [int]$_.id })
}

function Get-ADOWorkItems {
    param(
        [Parameter(Mandatory)]
        [int[]]$Ids,
        [string[]]$Fields,
        [ValidateSet("None", "Relations", "Fields", "Links", "All")]
        [string]$Expand = "None",
        [int]$BatchSize = 200
    )

    if ($null -eq $Ids -or @($Ids).Count -eq 0) {
        return @()
    }

    $cfg = Get-ADOConfig
    $items = [System.Collections.Generic.List[object]]::new()
    $expandQuery = if ($Expand -ne "None") { "&`$expand=$($Expand.ToLowerInvariant())" } else { "" }
    $fieldsQuery = if ($Fields -and $Fields.Count -gt 0) {
        "&fields=$([uri]::EscapeDataString(($Fields -join ',')))"
    } else {
        ""
    }

    for ($i = 0; $i -lt $Ids.Count; $i += $BatchSize) {
        $lastIndex = [Math]::Min($i + $BatchSize - 1, $Ids.Count - 1)
        $batch = $Ids[$i..$lastIndex]
        $url = "/_apis/wit/workitems?ids=$($batch -join ',')$fieldsQuery$expandQuery"
        $response = Invoke-ADO -Path $url -Method GET -Headers $cfg.Headers
        foreach ($workItem in $response.value) {
            $items.Add($workItem)
        }
    }

    return $items.ToArray()
}

function Get-ADOWorkItemsByWiql {
    param(
        [Parameter(Mandatory)]
        [string]$Wiql,
        [string[]]$Fields,
        [ValidateSet("None", "Relations", "Fields", "Links", "All")]
        [string]$Expand = "None",
        [int]$BatchSize = 200
    )

    $ids = @(Search-ADOWorkItemIds -Wiql $Wiql)
    if ($ids.Count -eq 0) {
        return @()
    }

    return @(Get-ADOWorkItems -Ids $ids -Fields $Fields -Expand $Expand -BatchSize $BatchSize)
}

function Get-ADOFieldValue {
    param(
        [Parameter(Mandatory)]
        [object]$Source,
        [Parameter(Mandatory)]
        [string]$FieldName,
        [object]$Default = $null
    )

    $fields = if ($Source.PSObject.Properties["fields"]) {
        $Source.fields
    } else {
        $Source
    }

    if ($null -eq $fields) {
        return $Default
    }

    $property = $fields.PSObject.Properties[$FieldName]
    if ($null -eq $property) {
        return $Default
    }

    return $property.Value
}

function Get-ADOWorkItem {
    param(
        [Parameter(Mandatory)]
        [int]$Id,
        [string[]]$Fields,
        [ValidateSet("None", "Relations", "Fields", "Links", "All")]
        [string]$Expand = "None"
    )

    $query = @()
    if ($Fields -and $Fields.Count -gt 0) {
        $query += "fields=$([uri]::EscapeDataString(($Fields -join ',')))"
    }
    if ($Expand -ne "None") {
        $query += "`$expand=$($Expand.ToLowerInvariant())"
    }

    $path = "/_apis/wit/workitems/$Id"
    if ($query.Count -gt 0) {
        $path += "?" + ($query -join "&")
    }

    return Invoke-ADO -Path $path -Method GET -Project
}

function New-ADOWorkItem {
    param(
        [Parameter(Mandatory)]
        [string]$Title,
        [string]$Type = "Issue",
        [string]$Description = "",
        [hashtable]$Fields,
        [switch]$BypassRules,
        [switch]$SuppressNotifications
    )

    $fieldMap = [ordered]@{
        "System.Title" = $Title
    }

    if (-not [string]::IsNullOrWhiteSpace($Description)) {
        $fieldMap["System.Description"] = $Description
    }

    if ($Fields) {
        foreach ($entry in $Fields.GetEnumerator()) {
            $fieldMap[$entry.Key] = $entry.Value
        }
    }

    $body = @(
        foreach ($entry in $fieldMap.GetEnumerator()) {
            @{
                op    = "add"
                path  = "/fields/$($entry.Key)"
                value = $entry.Value
            }
        }
    )

    $escapedType = [uri]::EscapeDataString("`$$Type")
    $query = @()
    if ($BypassRules) {
        $query += "bypassRules=true"
    }
    if ($SuppressNotifications) {
        $query += "suppressNotifications=true"
    }

    $path = "/_apis/wit/workitems/$escapedType"
    if ($query.Count -gt 0) {
        $path += "?" + ($query -join "&")
    }

    return Invoke-ADO -Path $path -Method PATCH -Project -ContentType "application/json-patch+json" -Body $body
}

function Update-ADOWorkItem {
    param(
        [Parameter(Mandatory)]
        [int]$Id,
        [Parameter(Mandatory)]
        [hashtable]$Fields,
        [switch]$BypassRules,
        [switch]$SuppressNotifications
    )

    $body = @(
        foreach ($entry in $Fields.GetEnumerator()) {
            @{
                op    = "add"
                path  = "/fields/$($entry.Key)"
                value = $entry.Value
            }
        }
    )

    $query = @()
    if ($BypassRules) {
        $query += "bypassRules=true"
    }
    if ($SuppressNotifications) {
        $query += "suppressNotifications=true"
    }

    $path = "/_apis/wit/workitems/$Id"
    if ($query.Count -gt 0) {
        $path += "?" + ($query -join "&")
    }

    return Invoke-ADO -Path $path -Method PATCH -Project -ContentType "application/json-patch+json" -Body $body
}

function Add-ADOWorkItemComment {
    param(
        [Parameter(Mandatory)]
        [int]$Id,
        [Parameter(Mandatory)]
        [string]$Text
    )

    $body = @{
        text = $Text
    }

    return Invoke-ADO -Path "/_apis/wit/workItems/$Id/comments" -Method POST -Project -Body $body -ApiVersionOverride "7.1-preview.3"
}

function Get-ADOProjects {
    return (Invoke-ADO -Path "/_apis/projects").value
}

function Get-ADORepos {
    return (Invoke-ADO -Path "/_apis/git/repositories" -Project).value
}

function Get-ADOBranches {
    param(
        [Parameter(Mandatory)]
        [string]$RepoId
    )

    return (Invoke-ADO -Path "/_apis/git/repositories/$RepoId/refs?filter=heads/" -Project).value
}

function Get-ADOPullRequests {
    param(
        [Parameter(Mandatory)]
        [string]$RepoId,
        [string]$Status = "active"
    )

    return (Invoke-ADO -Path "/_apis/git/repositories/$RepoId/pullrequests?searchCriteria.status=$Status" -Project).value
}

function Get-ADOPipelines {
    return (Invoke-ADO -Path "/_apis/pipelines" -Project).value
}

function Get-ADOBuilds {
    param(
        [int]$Top = 10
    )

    return (Invoke-ADO -Path "/_apis/build/builds?`$top=$Top" -Project).value
}

function Start-ADOBuild {
    param(
        [Parameter(Mandatory)]
        [int]$DefinitionId,
        [string]$Branch = "refs/heads/main"
    )

    $body = @{
        definition   = @{ id = $DefinitionId }
        sourceBranch = $Branch
    }

    return Invoke-ADO -Path "/_apis/build/builds" -Method POST -Project -Body $body
}

function Get-ADOTeams {
    return (Invoke-ADO -Path "/_apis/teams" -Project).value
}

function Get-ADOSprints {
    return (Invoke-ADO -Path "/_apis/work/teamsettings/iterations" -Project).value
}

function Get-ADOCurrentSprint {
    $response = Invoke-ADO -Path "/_apis/work/teamsettings/iterations?`$timeframe=current" -Project
    return @($response.value)
}
