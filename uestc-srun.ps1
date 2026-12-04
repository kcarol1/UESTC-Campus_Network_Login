#Requires -Version 5.1
<#
.SYNOPSIS
    电子科技大学深澜校园网原生 Windows 命令行客户端。

.DESCRIPTION
    只使用 Windows PowerShell/.NET，无需 Python 或第三方模块。
    默认执行 connect：已在线时直接返回，未在线时自动登录。

.EXAMPLE
    .\uestc-srun.ps1 connect
    .\uestc-srun.ps1 status
    .\uestc-srun.ps1 login -Username "你的学号@dx"
    .\uestc-srun.ps1 logout
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet("connect", "login", "status", "logout", "self-test")]
    [string]$Action = "connect",

    [Alias("u")]
    [string]$Username,

    [ValidateRange(1, 120)]
    [int]$Timeout = 8,

    [string]$Ip,

    [string]$BindIp,

    [string]$Server = "http://10.253.0.235",

    [ValidatePattern("^[0-9]+$")]
    [string]$AcId = "3"
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

try {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [Console]::OutputEncoding = $utf8
    [Console]::InputEncoding = $utf8
    $OutputEncoding = $utf8
}
catch {
    # Older redirected consoles may reject an encoding change; authentication is unaffected.
}

$script:NValue = "200"
$script:TypeValue = "1"
$script:DoubleStack = "0"
$script:EncVersion = "srun_bx1"
$script:StandardBase64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
$script:SRunBase64 = "LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA"
$script:Mask32 = [uint64]4294967295
$script:Delta = [uint64]2654435769
$script:BindEndPoint = $null

function Read-LocalConfig {
    $result = @{}
    $configPath = Join-Path $PSScriptRoot ".env"
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        return $result
    }

    foreach ($rawLine in [System.IO.File]::ReadAllLines($configPath, [System.Text.Encoding]::UTF8)) {
        $line = $rawLine.Trim()
        if (-not $line -or $line.StartsWith("#")) {
            continue
        }
        if ($line.StartsWith("export ")) {
            $line = $line.Substring(7).TrimStart()
        }
        $separator = $line.IndexOf("=")
        if ($separator -lt 1) {
            continue
        }
        $key = $line.Substring(0, $separator).Trim()
        if ($key -notin @("SRUN_USERNAME", "SRUN_PASSWORD", "SRUN_IP", "SRUN_BIND_IP")) {
            continue
        }
        $value = $line.Substring($separator + 1).Trim()
        if ($value.Length -ge 2) {
            $first = $value[0]
            $last = $value[$value.Length - 1]
            if (($first -eq '"' -and $last -eq '"') -or ($first -eq "'" -and $last -eq "'")) {
                $value = $value.Substring(1, $value.Length - 2)
            }
        }
        $result[$key] = $value
    }
    return $result
}

function ConvertTo-JsonString {
    param([AllowEmptyString()][string]$Value)

    $builder = New-Object System.Text.StringBuilder
    foreach ($character in $Value.ToCharArray()) {
        $number = [int]$character
        switch ($number) {
            8  { [void]$builder.Append("\b"); continue }
            9  { [void]$builder.Append("\t"); continue }
            10 { [void]$builder.Append("\n"); continue }
            12 { [void]$builder.Append("\f"); continue }
            13 { [void]$builder.Append("\r"); continue }
            34 { [void]$builder.Append('\"'); continue }
            92 { [void]$builder.Append("\\"); continue }
        }
        if ($number -lt 32) {
            [void]$builder.Append(("\u{0:x4}" -f $number))
        }
        else {
            [void]$builder.Append($character)
        }
    }
    return $builder.ToString()
}

function ConvertTo-PackedWords {
    param(
        [AllowEmptyString()][string]$Value,
        [bool]$AppendLength
    )

    $words = New-Object 'System.Collections.Generic.List[uint32]'
    for ($offset = 0; $offset -lt $Value.Length; $offset += 4) {
        [uint64]$word = 0
        for ($index = 0; $index -lt 4 -and ($offset + $index) -lt $Value.Length; $index++) {
            [uint64]$unit = [int]$Value[$offset + $index]
            $word = $word -bor ($unit -shl ($index * 8))
        }
        [void]$words.Add([uint32]($word -band $script:Mask32))
    }
    if ($AppendLength) {
        [void]$words.Add([uint32]$Value.Length)
    }
    return [uint32[]]$words.ToArray()
}

function Invoke-XEncode {
    param(
        [AllowEmptyString()][string]$Value,
        [AllowEmptyString()][string]$Key
    )

    if (-not $Value) {
        return [byte[]]@()
    }

    [uint32[]]$data = @(ConvertTo-PackedWords -Value $Value -AppendLength $true)
    [uint32[]]$initialKey = @(ConvertTo-PackedWords -Value $Key -AppendLength $false)
    $keyWords = New-Object 'System.Collections.Generic.List[uint32]'
    foreach ($keyWord in $initialKey) {
        [void]$keyWords.Add($keyWord)
    }
    while ($keyWords.Count -lt 4) {
        [void]$keyWords.Add(0)
    }

    $last = $data.Length - 1
    [uint64]$z = $data[$last]
    [uint64]$sum = 0
    $rounds = 6 + [Math]::Floor(52 / $data.Length)

    for ($round = 0; $round -lt $rounds; $round++) {
        $sum = ($sum + $script:Delta) -band $script:Mask32
        [int]$e = [int](($sum -shr 2) -band 3)
        for ($position = 0; $position -le $last; $position++) {
            if ($position -eq $last) {
                [uint64]$y = $data[0]
            }
            else {
                [uint64]$y = $data[$position + 1]
            }

            [uint64]$mixed = ($z -shr 5) -bxor (($y -shl 2) -band $script:Mask32)
            [uint64]$part = ($y -shr 3) -bxor ((($z -shl 4) -band $script:Mask32) -bxor ($sum -bxor $y))
            $mixed = ($mixed + $part) -band $script:Mask32
            $keyIndex = (($position -band 3) -bxor $e)
            $mixed = ($mixed + ([uint64]$keyWords[$keyIndex] -bxor $z)) -band $script:Mask32
            [uint64]$newValue = ([uint64]$data[$position] + $mixed) -band $script:Mask32
            $data[$position] = [uint32]$newValue
            $z = $newValue
        }
    }

    $bytes = New-Object byte[] ($data.Length * 4)
    for ($index = 0; $index -lt $data.Length; $index++) {
        $wordBytes = [BitConverter]::GetBytes($data[$index])
        [Array]::Copy($wordBytes, 0, $bytes, $index * 4, 4)
    }
    return $bytes
}

function ConvertTo-SRunBase64 {
    param([byte[]]$Bytes)

    $encoded = [Convert]::ToBase64String($Bytes)
    $builder = New-Object System.Text.StringBuilder
    foreach ($character in $encoded.ToCharArray()) {
        $position = $script:StandardBase64.IndexOf($character)
        if ($position -ge 0) {
            [void]$builder.Append($script:SRunBase64[$position])
        }
        else {
            [void]$builder.Append($character)
        }
    }
    return $builder.ToString()
}

function ConvertTo-Hex {
    param([byte[]]$Bytes)
    return ([BitConverter]::ToString($Bytes)).Replace("-", "").ToLowerInvariant()
}

function Get-HmacMd5Hex {
    param(
        [string]$Key,
        [string]$Value
    )

    $hmac = New-Object System.Security.Cryptography.HMACMD5
    try {
        $hmac.Key = [System.Text.Encoding]::UTF8.GetBytes($Key)
        return ConvertTo-Hex ($hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Value)))
    }
    finally {
        $hmac.Dispose()
    }
}

function Get-Sha1Hex {
    param([string]$Value)

    $sha1 = [System.Security.Cryptography.SHA1]::Create()
    try {
        return ConvertTo-Hex ($sha1.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Value)))
    }
    finally {
        $sha1.Dispose()
    }
}

function Test-ExcludedAddress {
    param([System.Net.IPAddress]$Address)

    $bytes = $Address.GetAddressBytes()
    if ($bytes[0] -eq 127 -or ($bytes[0] -eq 169 -and $bytes[1] -eq 254)) {
        return $true
    }
    if ($bytes[0] -eq 198 -and ($bytes[1] -eq 18 -or $bytes[1] -eq 19)) {
        return $true
    }
    if ($bytes[0] -eq 100 -and $bytes[1] -ge 64 -and $bytes[1] -le 127) {
        return $true
    }
    return $false
}

function Get-CommonPrefixLength {
    param(
        [System.Net.IPAddress]$Left,
        [System.Net.IPAddress]$Right
    )

    $leftBytes = $Left.GetAddressBytes()
    $rightBytes = $Right.GetAddressBytes()
    $count = 0
    for ($index = 0; $index -lt 4; $index++) {
        $xor = $leftBytes[$index] -bxor $rightBytes[$index]
        if ($xor -eq 0) {
            $count += 8
            continue
        }
        for ($bit = 7; $bit -ge 0; $bit--) {
            if (($xor -band (1 -shl $bit)) -ne 0) {
                return $count
            }
            $count++
        }
    }
    return $count
}

function Find-CampusAddress {
    param([System.Net.IPAddress]$ServerAddress)

    $routeAddress = $null
    $probe = New-Object System.Net.Sockets.Socket(
        [System.Net.Sockets.AddressFamily]::InterNetwork,
        [System.Net.Sockets.SocketType]::Dgram,
        [System.Net.Sockets.ProtocolType]::Udp
    )
    try {
        $probe.Connect($ServerAddress, 80)
        $routeAddress = ([System.Net.IPEndPoint]$probe.LocalEndPoint).Address
    }
    catch {
        $routeAddress = $null
    }
    finally {
        $probe.Dispose()
    }

    $candidates = @{}
    foreach ($adapter in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($adapter.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) {
            continue
        }
        if ($adapter.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Tunnel) {
            continue
        }
        foreach ($unicast in $adapter.GetIPProperties().UnicastAddresses) {
            $address = $unicast.Address
            if ($address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
                continue
            }
            if (-not (Test-ExcludedAddress $address)) {
                $candidates[$address.ToString()] = $address
            }
        }
    }

    if ($candidates.Count -eq 0) {
        throw "无法检测本地出口 IPv4，请使用 -BindIp 指定电脑本地地址"
    }

    if ($routeAddress -and $candidates.ContainsKey($routeAddress.ToString())) {
        return $routeAddress
    }

    $serverBytes = $ServerAddress.GetAddressBytes()
    $bestAddress = $null
    $bestScore = [int]::MinValue
    foreach ($address in $candidates.Values) {
        $score = Get-CommonPrefixLength $address $ServerAddress
        $addressBytes = $address.GetAddressBytes()
        if ($addressBytes[0] -eq $serverBytes[0]) {
            $score += 100
        }
        if ($routeAddress -and $address.Equals($routeAddress)) {
            $score += 50
        }
        if ($score -gt $bestScore) {
            $bestScore = $score
            $bestAddress = $address
        }
    }
    return $bestAddress
}

function ConvertTo-QueryComponent {
    param([AllowEmptyString()][string]$Value)
    return [Uri]::EscapeDataString($Value)
}

function Invoke-PortalRequest {
    param(
        [string]$Endpoint,
        [object[]]$Parameters
    )

    $milliseconds = [long](([DateTime]::UtcNow - [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).TotalMilliseconds)
    $callback = "jQuery1124{0}_{1}" -f ([Guid]::NewGuid().ToString("N").Substring(0, 17)), $milliseconds
    $parts = New-Object 'System.Collections.Generic.List[string]'
    [void]$parts.Add("callback=$(ConvertTo-QueryComponent $callback)")
    foreach ($pair in $Parameters) {
        [void]$parts.Add("$(ConvertTo-QueryComponent ([string]$pair[0]))=$(ConvertTo-QueryComponent ([string]$pair[1]))")
    }
    [void]$parts.Add("_=$milliseconds")

    $requestUri = "{0}{1}?{2}" -f $script:ServerBase, $Endpoint, ($parts -join "&")
    $request = [System.Net.HttpWebRequest]::CreateHttp($requestUri)
    $request.Method = "GET"
    $request.Accept = "text/javascript, application/javascript, application/json, */*; q=0.01"
    $request.UserAgent = "Mozilla/5.0 SRun-PowerShell-CLI/1.0"
    $request.Referer = "$($script:ServerBase)/srun_portal_pc?ac_id=$AcId"
    $request.Timeout = $Timeout * 1000
    $request.ReadWriteTimeout = $Timeout * 1000
    $request.KeepAlive = $false
    $request.Proxy = $null
    $request.ServicePoint.BindIPEndPointDelegate = [System.Net.BindIPEndPoint] {
        param($servicePoint, $remoteEndPoint, $retryCount)
        return $script:BindEndPoint
    }

    $response = $null
    $reader = $null
    try {
        $response = [System.Net.HttpWebResponse]$request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $body = $reader.ReadToEnd().Trim().TrimEnd(';')
    }
    catch [System.Net.WebException] {
        throw "连接校园网门户失败：$($_.Exception.Message)；请检查路由器 WAN 连接及到门户的路由，必要时使用 -BindIp 指定电脑本地地址。"
    }
    finally {
        if ($reader) { $reader.Dispose() }
        if ($response) { $response.Dispose() }
    }

    if (-not $body.StartsWith("{")) {
        $left = $body.IndexOf("(")
        $right = $body.LastIndexOf(")")
        if ($left -lt 0 -or $right -le $left) {
            throw "门户返回内容不是有效的 JSONP"
        }
        $body = $body.Substring($left + 1, $right - $left - 1)
    }
    try {
        return $body | ConvertFrom-Json
    }
    catch {
        throw "无法解析门户响应"
    }
}

function Get-ResponseMessage {
    param($Data)

    foreach ($name in @("error_msg", "suc_msg", "res", "error", "ecode")) {
        $property = $Data.PSObject.Properties[$name]
        if ($property -and $null -ne $property.Value -and [string]$property.Value -notin @("", "0")) {
            return [string]$property.Value
        }
    }
    return "未知响应"
}

function Test-Online {
    param([switch]$Quiet)

    $data = Invoke-PortalRequest "/cgi-bin/rad_user_info" @(, @("ip", $script:CampusIp))
    $online = $data.PSObject.Properties["error"] -and [string]$data.error -eq "ok"
    if (-not $Quiet) {
        if ($online) {
            Write-Host "已在线（IP：$($script:CampusIp)）"
        }
        else {
            Write-Host "未在线（IP：$($script:CampusIp)，状态：$(Get-ResponseMessage $data)）"
        }
    }
    return [bool]$online
}

function ConvertTo-ValidIPv4 {
    param([string]$Value)
    $address = $null
    if ($Value -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or
        -not [System.Net.IPAddress]::TryParse($Value, [ref]$address) -or
        $address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        throw "无效的 IPv4 地址：$Value"
    }
    $bytes = $address.GetAddressBytes()
    if ($bytes[0] -eq 127 -or $bytes[0] -ge 224 -or $Value -eq '0.0.0.0' -or
        ($bytes[0] -eq 169 -and $bytes[1] -eq 254)) {
        throw "无效的 IPv4 地址：$Value"
    }
    return $address.ToString()
}

function Find-PortalAddress {
    foreach ($endpoint in @('/cgi-bin/rad_user_info', '/cgi-bin/get_challenge')) {
        $parameters = @()
        if ($endpoint -eq '/cgi-bin/get_challenge') {
            $parameters = @(@('username', ''), @('ip', ''))
        }
        $data = Invoke-PortalRequest $endpoint $parameters
        foreach ($name in @('client_ip', 'online_ip')) {
            $property = $data.PSObject.Properties[$name]
            if ($property -and $property.Value) {
                try { return ConvertTo-ValidIPv4 ([string]$property.Value) }
                catch { continue }
            }
        }
    }
    throw '门户未返回有效的认证 IPv4；请用 -Ip 或 SRUN_IP 指定路由器 WAN 口的校园网地址（直连时为电脑校园网地址）'
}

function Invoke-Login {
    param(
        [string]$LoginUsername,
        [string]$LoginPassword
    )

    $challengeData = Invoke-PortalRequest "/cgi-bin/get_challenge" @(
        @("username", $LoginUsername),
        @("ip", $script:CampusIp)
    )
    $challengeProperty = $challengeData.PSObject.Properties["challenge"]
    if (-not $challengeProperty -or -not $challengeProperty.Value) {
        throw "获取 challenge 失败：$(Get-ResponseMessage $challengeData)"
    }
    $token = [string]$challengeProperty.Value
    $hmac = Get-HmacMd5Hex $token $LoginPassword
    $userJson = ConvertTo-JsonString $LoginUsername
    $passwordJson = ConvertTo-JsonString $LoginPassword
    $ipJson = ConvertTo-JsonString $script:CampusIp
    $infoJson = "{`"username`":`"$userJson`",`"password`":`"$passwordJson`",`"ip`":`"$ipJson`",`"acid`":$AcId,`"enc_ver`":`"$($script:EncVersion)`"}"
    $info = "{SRBX1}" + (ConvertTo-SRunBase64 (Invoke-XEncode $infoJson $token))
    $checksumSource = $token + $LoginUsername + $token + $hmac + $token + $AcId + $token + $script:CampusIp + $token + $script:NValue + $token + $script:TypeValue + $token + $info
    $checksum = Get-Sha1Hex $checksumSource

    $data = Invoke-PortalRequest "/cgi-bin/srun_portal" @(
        @("action", "login"),
        @("username", $LoginUsername),
        @("password", "{MD5}$hmac"),
        @("os", "Windows 10"),
        @("name", "Windows"),
        @("nas_ip", ""),
        @("double_stack", $script:DoubleStack),
        @("chksum", $checksum),
        @("info", $info),
        @("ac_id", $AcId),
        @("ip", $script:CampusIp),
        @("n", $script:NValue),
        @("type", $script:TypeValue),
        @("captchaVal", ""),
        @("ap_id", ""),
        @("ap_ip", ""),
        @("mac", "")
    )
    $errorValue = if ($data.PSObject.Properties["error"]) { [string]$data.error } else { "" }
    $successValue = if ($data.PSObject.Properties["suc_msg"]) { [string]$data.suc_msg } else { "" }
    if ($errorValue -eq "ok" -or $successValue -in @("login_ok", "ip_already_online_error")) {
        Write-Host "登录成功（IP：$($script:CampusIp)）"
        return $true
    }
    [Console]::Error.WriteLine("登录失败：$(Get-ResponseMessage $data)")
    return $false
}

function Invoke-Logout {
    param([string]$LogoutUsername)

    $data = Invoke-PortalRequest "/cgi-bin/srun_portal" @(
        @("action", "logout"),
        @("username", $LogoutUsername),
        @("ip", $script:CampusIp),
        @("ac_id", $AcId)
    )
    $errorValue = if ($data.PSObject.Properties["error"]) { [string]$data.error } else { "" }
    $resultValue = if ($data.PSObject.Properties["res"]) { [string]$data.res } else { "" }
    if ($errorValue -eq "ok" -or $resultValue -eq "ok") {
        Write-Host "已注销（IP：$($script:CampusIp)）"
        return $true
    }
    [Console]::Error.WriteLine("注销失败：$(Get-ResponseMessage $data)")
    return $false
}

function Invoke-SelfTest {
    $testUsername = "202611012327@dx"
    $testPassword = "P@ssw0rd!"
    $testIp = "10.20.13.226"
    $testToken = "0123456789abcdef0123456789abcdef"
    $expectedHmac = "8500da20c6bb6ef53c0442ca909ac6b2"
    $expectedInfo = "{SRBX1}DGJAgMxkiQmVhBnTw0T5Rjn42yOQV2QNJwGn46z0i5zDO5jE1Aa8/rDTERoYdEWg71wyP2PB1YPsek9zlVTYn9ydt/EX7sui7eZUaYMOu2Cuu8tQi4Rs6omJVhtpUvnZo6ZhrVNfuD5Sxoml"
    $expectedChecksum = "96faf9f52d177609ef223c7818bba60b2494d503"

    $hmac = Get-HmacMd5Hex $testToken $testPassword
    $infoJson = "{`"username`":`"$testUsername`",`"password`":`"$testPassword`",`"ip`":`"$testIp`",`"acid`":3,`"enc_ver`":`"srun_bx1`"}"
    $info = "{SRBX1}" + (ConvertTo-SRunBase64 (Invoke-XEncode $infoJson $testToken))
    $checksumSource = $testToken + $testUsername + $testToken + $hmac + $testToken + "3" + $testToken + $testIp + $testToken + "200" + $testToken + "1" + $testToken + $info
    $checksum = Get-Sha1Hex $checksumSource

    if ($hmac -ne $expectedHmac) { throw "自检失败：HMAC-MD5 结果不一致" }
    if ($info -ne $expectedInfo) { throw "自检失败：XEncode/Base64 结果不一致" }
    if ($checksum -ne $expectedChecksum) { throw "自检失败：SHA-1 校验值不一致" }

    $testUsername = "测试@dx"
    $testPassword = "密Pa🔐"
    $testToken = "fedcba9876543210fedcba9876543210"
    $expectedHmac = "50063b418aad76a84e11a6b3b92736da"
    $expectedInfo = "{SRBX1}fR0/l8iVya3oMB4SMVgF9tu2v5EcueQ0Q2ZBjzIzL1VhVwkRx19UBx6jW5NU1zpqFKvNaZq1iAIV8or/I5ZU55w4NM8Cvku43ZRXwjh4l1P5g9lS9ZTDCcjv8/iMST9d"
    $expectedChecksum = "b21c0785840f57f21ede3cbb477c18c952c0d505"

    $hmac = Get-HmacMd5Hex $testToken $testPassword
    $infoJson = "{`"username`":`"$testUsername`",`"password`":`"$testPassword`",`"ip`":`"$testIp`",`"acid`":3,`"enc_ver`":`"srun_bx1`"}"
    $info = "{SRBX1}" + (ConvertTo-SRunBase64 (Invoke-XEncode $infoJson $testToken))
    $checksumSource = $testToken + $testUsername + $testToken + $hmac + $testToken + "3" + $testToken + $testIp + $testToken + "200" + $testToken + "1" + $testToken + $info
    $checksum = Get-Sha1Hex $checksumSource

    if ($hmac -ne $expectedHmac) { throw "Unicode 自检失败：HMAC-MD5 结果不一致" }
    if ($info -ne $expectedInfo) { throw "Unicode 自检失败：XEncode/Base64 结果不一致" }
    if ($checksum -ne $expectedChecksum) { throw "Unicode 自检失败：SHA-1 校验值不一致" }
    Write-Host "自检通过：PowerShell 动态认证计算与浏览器算法一致。"
}

function Get-PlainTextPassword {
    param($Config)

    if ($env:SRUN_PASSWORD) {
        return [string]$env:SRUN_PASSWORD
    }
    if ($Config.ContainsKey("SRUN_PASSWORD") -and $Config["SRUN_PASSWORD"]) {
        return [string]$Config["SRUN_PASSWORD"]
    }
    $secure = Read-Host "校园网密码（输入时不显示）" -AsSecureString
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    }
    finally {
        if ($pointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        }
    }
}

function Invoke-Main {
    if ($Action -eq "self-test") {
        Invoke-SelfTest
        return 0
    }

    $config = Read-LocalConfig
    $loginUsername = $Username
    if (-not $loginUsername) { $loginUsername = $env:SRUN_USERNAME }
    if (-not $loginUsername -and $config.ContainsKey("SRUN_USERNAME")) {
        $loginUsername = [string]$config["SRUN_USERNAME"]
    }

    $serverUri = $null
    if (-not [Uri]::TryCreate($Server, [UriKind]::Absolute, [ref]$serverUri) -or $serverUri.Scheme -notin @("http", "https") -or -not $serverUri.Host) {
        throw "无效的门户地址：$Server"
    }
    $script:ServerBase = $serverUri.AbsoluteUri.TrimEnd("/")
    $serverAddresses = [System.Net.Dns]::GetHostAddresses($serverUri.Host) | Where-Object {
        $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork
    }
    if (-not $serverAddresses) {
        throw "无法解析门户地址：$($serverUri.Host)"
    }

    if (-not $Ip) { $Ip = $env:SRUN_IP }
    if (-not $Ip -and $config.ContainsKey('SRUN_IP')) { $Ip = $config['SRUN_IP'] }
    if (-not $BindIp) { $BindIp = $env:SRUN_BIND_IP }
    if (-not $BindIp -and $config.ContainsKey('SRUN_BIND_IP')) { $BindIp = $config['SRUN_BIND_IP'] }
    $script:BindEndPoint = $null
    if ($BindIp) {
        $localAddress = [System.Net.IPAddress]::Parse((ConvertTo-ValidIPv4 $BindIp))
    }
    else { $localAddress = Find-CampusAddress $serverAddresses[0] }
    $script:BindEndPoint = New-Object System.Net.IPEndPoint($localAddress, 0)
    $script:CampusIp = if ($Ip) { ConvertTo-ValidIPv4 $Ip } else { Find-PortalAddress }
    Write-Host "校园网认证 IP：$($script:CampusIp)（本地出口：$localAddress）"

    if ($Action -eq "status") {
        if (Test-Online) { return 0 }
        return 1
    }

    if ($Action -eq "connect" -and (Test-Online -Quiet)) {
        Write-Host "校园网已连接（IP：$($script:CampusIp)），无需重复登录。"
        return 0
    }

    if (-not $loginUsername) {
        $loginUsername = Read-Host "校园网账号（电信产品请包含 @dx）"
    }
    if (-not $loginUsername) {
        throw "账号不能为空"
    }

    if ($Action -eq "logout") {
        if (Invoke-Logout $loginUsername) { return 0 }
        return 1
    }

    $password = Get-PlainTextPassword $config
    if (-not $password) {
        throw "密码不能为空"
    }
    try {
        if (Invoke-Login $loginUsername $password) { return 0 }
        return 1
    }
    finally {
        $password = $null
    }
}

try {
    $exitCode = Invoke-Main
    exit $exitCode
}
catch {
    [Console]::Error.WriteLine("错误：$($_.Exception.Message)")
    exit 2
}
