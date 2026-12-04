$Port     = 8044
$DataFile = "C:\RedirectService\links.json"

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://+:$Port/")
$listener.Start()

Write-Output "Redirect listener running on port $Port... Press Ctrl+C to stop."

try {
    while ($listener.IsListening) {
        $context  = $listener.GetContext()
        $request  = $context.Request
        $response = $context.Response

        $token = $request.Url.AbsolutePath.Trim('/')

        $statusCode = 404
        $bodyText   = "Not Found"

        if (-not [string]::IsNullOrWhiteSpace($token) -and (Test-Path $DataFile)) {
            try {
                $links = Get-Content $DataFile -Raw | ConvertFrom-Json
                $entry = $links.PSObject.Properties[$token]

                if ($entry) {
                    $expiresAt = [DateTime]::Parse($entry.Value.expiresAt).ToUniversalTime()
                    $nowUtc    = (Get-Date).ToUniversalTime()

                    if ($nowUtc -lt $expiresAt) {
                        # Decode any escaped '&' before setting RedirectLocation
                        $cleanTarget = [System.Text.RegularExpressions.Regex]::Unescape($entry.Value.target)
                        $response.StatusCode = 302
                        $response.RedirectLocation = $cleanTarget
                        $response.Headers.Add("Cache-Control", "no-store, no-cache, must-revalidate")
                        $response.Close()
                        continue
                    } else {
                        $statusCode = 410
                        $bodyText   = "This link has expired."
                    }
                }
            } catch {
                $statusCode = 500
                $bodyText   = "Server error reading redirect store."
            }
        }

        $response.StatusCode = $statusCode
        $buffer = [System.Text.Encoding]::UTF8.GetBytes($bodyText)
        $response.ContentLength64 = $buffer.Length
        $response.OutputStream.Write($buffer, 0, $buffer.Length)
        $response.Close()
    }
}
finally {
    $listener.Stop()
    $listener.Close()
}
