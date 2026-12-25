#Requires -Version 7.0
<#
.SYNOPSIS
    任意の整数を最短の PSFuck 式(使用文字: ' ( ) + . [ ])で表現するツール。

.DESCRIPTION
    PSFuck(7 文字種 ' ( ) + . [ ] だけで構成する PowerShell 式)において、
    指定した整数を評価させる最短の式を動的計画法(固定点反復)で探索する。

    探索は「値ごとの最短式」を求める関係の反復で実現する:
      - 0        : +''                (空文字列の数値変換)
      - 文字コード: '<c>'[''] に符号 + を前置(例 40 = +'('[''])
      - 範囲index : '('..']'(昇順) や ']'..'('(降順) など 6 種の範囲から文字を取り出す
      - 十進数字列 : 数字文字を連結して + で数値化
      - 和        : A + (B)、または右が文字コードなら A + Char(B)(int + char = int のため括弧不要)

    生成した式は実際に PowerShell で評価し、目的の整数を返すことを検証する。

.PARAMETER First
    1 個目。数字 1 つ指定時はその整数、2 つ指定時は範囲の下限。

.PARAMETER Second
    2 個目の数字(範囲の上限)。省略時は First のみ(単一整数)。

.PARAMETER Limit
    和の展開を行う上限値。大きいほど探索は厳密になるが遅くなる。既定 512。

.PARAMETER SkipVerify
    生成式の PowerShell 評価による検証を省略する(大量の数字を処理する場合)。

.EXAMPLE
    pwsh tools/psfuck.ps1 7
    -> 7 を表す最短 PSFuck 式を出力

.EXAMPLE
    pwsh tools/psfuck.ps1 1 12
    -> 1 から 12 までの各整数の最短式を JSON で出力
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0, Mandatory)]
    [long]$First,
    [Parameter(Position = 1)]
    [long]$Second,
    [int]$Limit = 512,
    [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'

# 未設定(到達不能)を示すコスト
$script:INF = [int]::MaxValue

# 十進数字列から整数を表す式を作る。構成不能なら $null。
function Get-DigitString {
    param([long]$n, [int[]]$ccost, [string[]]$cexpr)

    if ($n -le 0) { return $null }   # 0 は +'' が最短
    $s = [string]$n
    $k = $s.Length
    $total = 0
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($ch in $s.ToCharArray()) {
        $code = [int]$ch             # '0'..'9' => 48..57
        if ($ccost[$code] -ge $script:INF) { return $null }
        $total += $ccost[$code]
        $parts.Add($cexpr[$code])
    }
    if ($k -eq 1) {
        # +(''+C) : 空文字と連結して文字列にし、+ で数値化
        return [pscustomobject]@{ cost = 6 + $total; expr = "+(''+" + $parts[0] + ")" }
    }
    # +(C1+C2+...+Ck) : 文字同士の連結で文字列を作り、+ で数値化
    return [pscustomobject]@{ cost = ($k + 2) + $total; expr = "+(" + ($parts -join "+") + ")" }
}

# 値 0..Lim の最短整数式と、文字コードごとの最短文字式を固定点反復で求める。
function New-PsFuckTable {
    param([int]$Lim)

    $cost = [int[]]::new($Lim + 1)     # 整数値ごとの最短長
    $expr = [string[]]::new($Lim + 1)  # 整数値ごとの最短式
    for ($i = 0; $i -le $Lim; $i++) { $cost[$i] = $script:INF }

    $ccost = [int[]]::new(94)          # 文字コードごとの最短長(文字式)
    $cexpr = [string[]]::new(94)       # 文字コードごとの最短文字式
    for ($i = 0; $i -lt 94; $i++) { $ccost[$i] = $script:INF }

    # --- シード: 7 文字種そのものの文字式 '<c>'[''] (index ''=0) ---
    $litChars = @(
        @{ code = 39; expr = "''''['']" }   # '
        @{ code = 40; expr = "'('['']" }    # (
        @{ code = 41; expr = "')'['']" }    # )
        @{ code = 43; expr = "'+'['']" }    # +
        @{ code = 46; expr = "'.'['']" }    # .
        @{ code = 91; expr = "'['['']" }    # [
        @{ code = 93; expr = "']'['']" }    # ]
    )
    foreach ($lc in $litChars) {
        $ccost[$lc.code] = $lc.expr.Length
        $cexpr[$lc.code] = $lc.expr
    }

    # 0 は +''
    $cost[0] = 3
    $expr[0] = "+''"

    # 文字コードそのもの(符号 + 前置): 例 40 = +'('['']
    foreach ($lc in $litChars) {
        $c = 1 + $ccost[$lc.code]
        if ($c -lt $cost[$lc.code]) {
            $cost[$lc.code] = $c
            $expr[$lc.code] = "+" + $cexpr[$lc.code]
        }
    }

    # 範囲インデックスに使える範囲。端は 7 文字種から ' を除いた 40,41,43,46,91,93 のみ
    # (' はエスケープが必要で高コストなため端にしない)。
    # 昇順は下端 lo から上端 93 へ(index = code-lo)、降順は上端 hi から下端 40 へ(index = hi-code)。
    # 範囲リテラルはいずれも 8 文字(+括弧 2 文字)なので、コストは一律 12 + index の式コスト。
    $ranges = @(
        @{ lit = "'('..']'"; lo = 40; hi = 93; desc = $false }
        @{ lit = "')'..']'"; lo = 41; hi = 93; desc = $false }
        @{ lit = "'+'..']'"; lo = 43; hi = 93; desc = $false }
        @{ lit = "'.'..']'"; lo = 46; hi = 93; desc = $false }
        @{ lit = "']'..'('"; lo = 40; hi = 93; desc = $true }
        @{ lit = "'['..'('"; lo = 40; hi = 91; desc = $true }
    )

    # --- 固定点反復 ---
    $pass = 0
    $changed = $true
    while ($changed -and $pass -lt 60) {
        $changed = $false
        $pass++

        # (A) 範囲インデックスによる文字式
        #     複数の範囲を試し、コードごとの最短式を選ぶ。
        foreach ($rg in $ranges) {
            for ($v = $rg.lo; $v -le $rg.hi; $v++) {
                if ($rg.desc) { $idx = $rg.hi - $v } else { $idx = $v - $rg.lo }
                if ($idx -le $Lim -and $cost[$idx] -lt $script:INF) {
                    $c = 12 + $cost[$idx]
                    if ($c -lt $ccost[$v]) {
                        $ccost[$v] = $c
                        $cexpr[$v] = "(" + $rg.lit + ")[" + $expr[$idx] + "]"
                        $changed = $true
                    }
                }
            }
        }

        # (B) 文字式に符号 + を前置して整数化(+Char => コード値)
        for ($v = 39; $v -le 93; $v++) {
            if ($ccost[$v] -lt $script:INF) {
                $c = 1 + $ccost[$v]
                if ($c -lt $cost[$v]) {
                    $cost[$v] = $c
                    $expr[$v] = "+" + $cexpr[$v]
                    $changed = $true
                }
            }
        }

        # (C) 十進数字列から整数化
        for ($v = 1; $v -le $Lim; $v++) {
            $ds = Get-DigitString $v $ccost $cexpr
            if ($null -ne $ds -and $ds.cost -lt $cost[$v]) {
                $cost[$v] = $ds.cost
                $expr[$v] = $ds.expr
                $changed = $true
            }
        }

        # (D) 和
        for ($a = 1; $a -le $Lim; $a++) {
            if ($cost[$a] -ge $script:INF) { continue }
            # (D1) 一般形: A + (B)  (右オペランドを括弧で包み '++' を回避)
            $maxb = $Lim - $a
            for ($b = 1; $b -le $maxb; $b++) {
                if ($cost[$b] -ge $script:INF) { continue }
                $s = $a + $b
                $c = $cost[$a] + $cost[$b] + 3
                if ($c -lt $cost[$s]) {
                    $cost[$s] = $c
                    $expr[$s] = $expr[$a] + "+(" + $expr[$b] + ")"
                    $changed = $true
                }
            }
            # (D2) 文字トリック: A + Char(B)
            #     右オペランドが文字コードなら int + char = int(文字はコード値に変換)。
            #     右が ' で始まるため '++' にならず、括弧不要で 3 文字短縮できる。
            for ($b = 39; $b -le 93; $b++) {
                $s = $a + $b
                if ($s -gt $Lim) { break }
                if ($ccost[$b] -ge $script:INF) { continue }
                $c = $cost[$a] + 1 + $ccost[$b]
                if ($c -lt $cost[$s]) {
                    $cost[$s] = $c
                    $expr[$s] = $expr[$a] + "+" + $cexpr[$b]
                    $changed = $true
                }
            }
        }
    }

    return [pscustomobject]@{
        Lim   = $Lim
        Cost  = $cost
        Expr  = $expr
        CCost = $ccost
        CExpr = $cexpr
    }
}

# 整数 n の最短式を返す。
function Get-PsFuckExpression {
    param([long]$n, $table)

    if ($n -lt 0) { throw "負の数は表現できません: $n" }

    if ($n -le $table.Lim -and $table.Cost[$n] -lt $script:INF) {
        return $table.Expr[$n]
    }
    # テーブル範囲外(大きい数)は十進数字列で構成
    $ds = Get-DigitString $n $table.CCost $table.CExpr
    if ($null -ne $ds) { return $ds.expr }
    throw "整数 $n の式を構成できませんでした"
}

# 式が実際に n を返すか PowerShell で検証する。
function Test-PsFuckExpression {
    param([string]$code, [long]$n)
    try {
        $v = & ([scriptblock]::Create($code))
        if ($null -eq $v) { return $false }
        if ($v -is [string] -or $v -is [char]) { return $false }
        return ([double]$v -eq [double]$n)
    } catch {
        return $false
    }
}

# ---------------- main ----------------
if ($First -lt 0) { throw "数字は 0 以上を指定してください: $First" }
$twoArgs = $PSBoundParameters.ContainsKey('Second')

if ($twoArgs) {
    if ($Second -lt $First) { throw "2 つ目の数字は 1 つ目以上である必要があります" }
    $lim = [Math]::Min([Math]::Max($Second, 100), $Limit)
    $table = New-PsFuckTable $lim
    $results = [System.Collections.Generic.List[object]]::new()
    for ($n = $First; $n -le $Second; $n++) {
        $e = Get-PsFuckExpression $n $table
        if (-not $SkipVerify -and -not (Test-PsFuckExpression $e $n)) {
            throw "検証に失敗しました: $n => $e"
        }
        $results.Add([pscustomobject]@{ number = $n; code = $e; length = $e.Length })
    }
    # List として渡すと要素が 1 個でも JSON 配列として出力される
    ConvertTo-Json -InputObject $results -Depth 4
}
else {
    $lim = [Math]::Min([Math]::Max($First, 100), $Limit)
    $table = New-PsFuckTable $lim
    $e = Get-PsFuckExpression $First $table
    if (-not $SkipVerify -and -not (Test-PsFuckExpression $e $First)) {
        throw "検証に失敗しました: $First => $e"
    }
    $e
}
