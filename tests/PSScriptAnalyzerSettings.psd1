@{
    # Analyzer settings for the offline test suite. The tests replace the web
    # cmdlets with stubs on purpose (PSAvoidOverwritingBuiltInCmdlets), the
    # stubs declare every parameter the scripts pass without using them
    # (PSReviewUnusedParameter), build throw-away credentials from literal
    # strings (PSAvoidUsingConvertToSecureStringWithPlainText) and name helper
    # functions New-* (PSUseShouldProcessForStateChangingFunctions). The
    # stand-in uagdeploy.ps1 under fixtures/fakepkg mirrors the stock
    # parameter block, unused parameters included. Import.Tests.ps1 sets
    # script variables the lifted functions read under strict mode
    # (PSUseDeclaredVarsMoreThanAssignments).
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSAvoidUsingWriteHost', 'PSUseSingularNouns',
        'PSAvoidOverwritingBuiltInCmdlets', 'PSReviewUnusedParameter',
        'PSAvoidUsingConvertToSecureStringWithPlainText',
        'PSUseShouldProcessForStateChangingFunctions', 'PSUseBOMForUnicodeEncodedFile',
        'PSUseDeclaredVarsMoreThanAssignments'
    )
}
