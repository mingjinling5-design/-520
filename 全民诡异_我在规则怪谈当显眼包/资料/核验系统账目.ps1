param(
    [Parameter(Mandatory=$true)][string]$ContractPath,
    [switch]$WriteReport
)

$ErrorActionPreference = 'Stop'

# 所有正文/报告都是无 BOM 的 UTF-8。Windows PowerShell 5.1 的
# Get-Content 和 [IO.File]::ReadAllText 在没有 BOM 时按系统 ANSI 代码页解码，
# 中文会变成乱码，JSON 里的引号也会被吞掉，导致 ConvertFrom-Json 抛
# "Invalid object passed in"。这里统一显式按 UTF-8 读取。
function Read-Utf8Text([string]$path) {
    return [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false))
}

function Read-Utf8Json([string]$path) {
    return (Read-Utf8Text $path) | ConvertFrom-Json
}

$novelRoot = Split-Path -Parent $PSScriptRoot
$contractSource = Read-Utf8Text ((Resolve-Path -LiteralPath $ContractPath).Path)
$expectedRows = @([regex]::Matches($contractSource, '(?m)^(\d{3})《([^》]+)》(?:\+)?(\d+)/(?:-)?(\d+)：') | ForEach-Object {
    [pscustomobject]@{chapter=[int]$_.Groups[1].Value;title=$_.Groups[2].Value;income=[int]$_.Groups[3].Value;spend=[int]$_.Groups[4].Value}
})
if ($expectedRows.Count -ne 30) { throw 'The volume contract must define 30 chapter ledger rows.' }
$countReport = Read-Utf8Json (Join-Path $PSScriptRoot '字数核验.json')
if ($countReport.structuralStatus -ne 'verified') { throw 'Verify chapter structure before checking the ledger.' }

function Convert-LedgerNumber([string]$numberText) {
    if ($numberText -match '^\d+$') { return [int]$numberText }
    $numberText = $numberText.Trim()
    $digits = @{'零'=0;'一'=1;'二'=2;'三'=3;'四'=4;'五'=5;'六'=6;'七'=7;'八'=8;'九'=9;'两'=2}
    if ($digits.ContainsKey($numberText)) { return $digits[$numberText] }

    # 依次处理 "百"、"十" 两级。正文里会出现"一百六十四"这样的写法，
    # 旧实现只认"十"级，遇到"百"会把整串判为无法识别；更糟的是账目正则在
    # "百"处截断，把"一百六十四"截成"一"解析成 1，导致账目静默算错。
    $total = 0
    $rest = $numberText
    foreach ($unit in @(@('百', 100), @('十', 10))) {
        $mark = $unit[0]
        $scale = $unit[1]
        $at = $rest.IndexOf($mark)
        if ($at -lt 0) { continue }
        $head = $rest.Substring(0, $at)
        if ($head -eq '') {
            $multiplier = 1
        } elseif ($digits.ContainsKey($head)) {
            $multiplier = $digits[$head]
        } else {
            throw "Unrecognized ledger number: $numberText"
        }
        $total += $multiplier * $scale
        $rest = $rest.Substring($at + 1)
    }
    if ($rest -ne '') {
        if (-not $digits.ContainsKey($rest)) { throw "Unrecognized ledger number: $numberText" }
        $total += $digits[$rest]
    }
    if ($total -eq 0 -and $numberText -ne '零') { throw "Unrecognized ledger number: $numberText" }
    return $total
}

$ledger = @()
$paragraphs = @()
$writingTraceCandidates = @()
$sourceCache = @{}
foreach ($expected in $expectedRows) {
    $chapterRows = @($countReport.chapterCounts | Where-Object chapter -eq $expected.chapter)
    if ($chapterRows.Count -ne 1) { throw "Expected one formal chapter $($expected.chapter)." }
    $chapter = $chapterRows[0]
    if (-not $sourceCache.ContainsKey($chapter.file)) {
        $sourceCache[$chapter.file] = Read-Utf8Text (Join-Path (Join-Path $novelRoot '正文') $chapter.file)
    }
    $match = [regex]::Match($sourceCache[$chapter.file], '(?ms)^## 第' + ('{0:D3}' -f $chapter.chapter) + '章 [^\r\n]+\r?\n(.*?)(?=^## 第\d{3}章 |\z)')
    if (-not $match.Success) { throw "Missing body for chapter $($chapter.chapter)." }
    $body = $match.Groups[1].Value
    $systemText = ([regex]::Matches($body, '【[^】]*】') | ForEach-Object Value) -join "`n"
    $income = 0
    $spend = 0
    foreach ($item in [regex]::Matches($systemText, '(?:获得破防值|破防值增加|破防值[＋+])[：:\s]*([零一二三四五六七八九十百两0-9]+)')) {
        $income += Convert-LedgerNumber $item.Groups[1].Value
    }
    foreach ($item in [regex]::Matches($systemText, '(?:(?:消耗|支出|扣除)(?:破防值)?|破防值[－-])[：:\s]*([零一二三四五六七八九十百两0-9]+)')) {
        $spend += Convert-LedgerNumber $item.Groups[1].Value
    }
    $ledger += [pscustomobject]@{
        chapter=$chapter.chapter; income=$income; spend=$spend
        expectedIncome=$expected.income; expectedSpend=$expected.spend
        matches=($income -eq $expected.income -and $spend -eq $expected.spend)
    }
    foreach ($item in [regex]::Matches($body, '第[〇一二三四五六七八九十百零两0-9]{1,8}章|总纲|本合同|此处省略|略写')) {
        $writingTraceCandidates += [pscustomobject]@{chapter=$chapter.chapter;text=$item.Value}
    }
    foreach ($paragraph in [regex]::Split($body, '\r?\n\s*\r?\n')) {
        $normalized = [regex]::Replace($paragraph, '\s', '')
        if ([regex]::Matches($normalized, '[\u4e00-\u9fff]').Count -ge 30) {
            $paragraphs += [pscustomobject]@{chapter=$chapter.chapter;text=$normalized}
        }
    }
}
$mismatches = @($ledger | Where-Object {-not $_.matches})
$repeatedParagraphs = @($paragraphs | Group-Object text | Where-Object Count -gt 1 | ForEach-Object {
    [pscustomobject]@{chapters=@($_.Group.chapter);text=$_.Name}
})
$result = [ordered]@{
    checkedAt=[DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8)).ToString('yyyy-MM-dd HH:mm:ss zzz')
    contract=(Split-Path -Leaf $ContractPath);chapters=$ledger.Count
    income=($ledger | Measure-Object income -Sum).Sum
    spend=($ledger | Measure-Object spend -Sum).Sum
    ledger=$ledger;mismatches=$mismatches
    writingTraceCandidates=$writingTraceCandidates;repeatedLongParagraphs=$repeatedParagraphs
    reviewNote='Ledger declarations are checked against the volume plan. Trace candidates and repeated prose require editorial review; this does not prove narrative quality or cash/causal continuity.'
}
if ($mismatches.Count -gt 0) {
    $mismatches | ConvertTo-Json -Depth 4 | Write-Output
    throw 'System ledger mismatch; inspect the actual prose and parser before changing either.'
}
if ($WriteReport) {
    $reportName = ([IO.Path]::GetFileNameWithoutExtension($ContractPath) -replace '续写合同$', '') + '质量核验.json'
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot $reportName), ($result | ConvertTo-Json -Depth 7), [Text.UTF8Encoding]::new($false))
}
[pscustomobject]@{chapters=$ledger.Count;income=$result.income;spend=$result.spend;net=$result.income-$result.spend;ledgerMismatches=$mismatches.Count;writingTraceCandidates=$writingTraceCandidates;repeatedLongParagraphs=$repeatedParagraphs;reportWritten=[bool]$WriteReport} | ConvertTo-Json -Depth 5
