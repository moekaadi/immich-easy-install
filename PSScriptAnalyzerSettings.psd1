@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSUseShouldProcessForStateChangingFunctions', # plain installer helpers, not cmdlets
        'PSAvoidUsingWriteHost',                       # interactive console UI
        'PSUseSingularNouns'                           # Set-EnvFileValues and Test-ComposeRestartPolicies are intentionally plural
    )
}
