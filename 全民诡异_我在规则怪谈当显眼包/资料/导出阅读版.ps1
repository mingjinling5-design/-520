param([string]$ReportPath = (Join-Path $PSScriptRoot '字数核验.json'))

$ErrorActionPreference = 'Stop'

# 正文与报告都是无 BOM 的 UTF-8。Windows PowerShell 5.1 的 Get-Content 和
# [IO.File]::ReadAllText 在无 BOM 时按系统 ANSI 代码页解码，中文会变乱码，
# JSON 里的引号也会被吞掉，导致 ConvertFrom-Json 报 Invalid object passed in。
function Read-Utf8Text([string]$path) {
    return [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false))
}

function Read-Utf8Json([string]$path) {
    return (Read-Utf8Text $path) | ConvertFrom-Json
}

$novelRoot = Split-Path -Parent $PSScriptRoot
$report = Read-Utf8Json $ReportPath
if ($report.structuralStatus -ne 'verified') { throw 'Verify the manuscript before exporting.' }
$volumeNames = @([regex]::Matches((Read-Utf8Text (Join-Path $novelRoot '总纲.md')), '(?m)^## 第[^\r\n]+卷 ([^\r\n]+)') | ForEach-Object { $_.Groups[1].Value })
$builder = [Text.StringBuilder]::new()
[void]$builder.AppendLine('全民诡异：我在规则怪谈当显眼包')
[void]$builder.AppendLine('靠热梗把 BOSS 整破防了')
[void]$builder.AppendLine(('第001—{0:D3}章正式阅读版' -f [int]$report.completedChapters))
$han = 0
$nonWhitespace = 0
$chapters = @($report.chapterCounts | Sort-Object chapter)
$verifiedSources = @{}
foreach ($chapter in $chapters) {
    $volumeIndex = [int][Math]::Ceiling($chapter.chapter / 30.0) - 1
    if ($volumeIndex -ge $volumeNames.Count) { throw 'Missing volume title.' }
    if (($chapter.chapter - 1) % 30 -eq 0) {
        [void]$builder.AppendLine()
        [void]$builder.AppendLine(('第{0}卷 {1}' -f ($volumeIndex + 1), $volumeNames[$volumeIndex]))
    }
    $path = Join-Path (Join-Path $novelRoot '正文') $chapter.file
    if (-not $verifiedSources.ContainsKey($chapter.file)) {
        $source = Read-Utf8Text $path
        $checks = @($report.fileChecks | Where-Object { $_.file -eq $chapter.file })
        if ($checks.Count -ne 1 -or $checks[0].semanticSha256 -notmatch '^[0-9a-fA-F]{64}$') {
            throw "Missing verification hash: $($chapter.file). Verify the manuscript again."
        }
        $hasher = [Security.Cryptography.SHA256]::Create()
        try {
            $semantic = [regex]::Replace($source, '\s', '')
            $hash = [BitConverter]::ToString($hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($semantic))).Replace('-', '')
        } finally {
            $hasher.Dispose()
        }
        if ($hash -ine $checks[0].semanticSha256) {
            throw "Manuscript changed since verification: $($chapter.file)."
        }
        $verifiedSources[$chapter.file] = $source
    }
    $source = $verifiedSources[$chapter.file]
    $pattern = '(?ms)^## 第' + ('{0:D3}' -f $chapter.chapter) + '章 [^\r\n]+\r?\n(.*?)(?=^## 第\d{3}章 |\z)'
    $match = [regex]::Match($source, $pattern)
    if (-not $match.Success) { throw "Missing chapter $($chapter.chapter)." }
    $body = $match.Groups[1].Value.Trim()
    $chapterHan = [regex]::Matches($body, '[\u4e00-\u9fff]').Count
    $chapterNonWhitespace = [regex]::Replace($body, '\s', '').Length
    if ($chapterHan -ne $chapter.han -or $chapterNonWhitespace -ne $chapter.nonWhitespace) {
        throw "Chapter changed since verification: $($chapter.chapter)."
    }
    $han += $chapterHan
    $nonWhitespace += $chapterNonWhitespace
    [void]$builder.AppendLine()
    [void]$builder.AppendLine(('第{0:D3}章 {1}' -f $chapter.chapter, $chapter.title))
    [void]$builder.AppendLine()
    [void]$builder.AppendLine($body)
}
if ($chapters.Count -ne $report.completedChapters -or $han -ne $report.totalHan -or $nonWhitespace -ne $report.totalNonWhitespace) {
    throw 'Reading export totals do not match the verified manuscript.'
}
$outputPath = Join-Path $novelRoot ('全民诡异_第001-{0:D3}章_阅读版.txt' -f [int]$report.completedChapters)
[IO.File]::WriteAllText($outputPath, $builder.ToString(), [Text.UTF8Encoding]::new($true))
$readback = Read-Utf8Text $outputPath
if ($readback -cne $builder.ToString() -or [regex]::Matches($readback, '(?m)^第\d{3}章 ').Count -ne $chapters.Count) {
    throw 'Reading export readback mismatch.'
}
[pscustomobject]@{path=$outputPath;chapters=$chapters.Count;bodyHan=$han;bodyNonWhitespace=$nonWhitespace;bytes=(Get-Item -LiteralPath $outputPath).Length} | ConvertTo-Json
