*** Settings ***
Documentation     Shared Compose invocation for the test suites. Always passes
...               explicit -f files, an empty --env-file (no project .env), and
...               an isolated project name.
Library           Process

*** Variables ***
${TEST_DIR}         ${CURDIR}${/}..
${ROOT}             ${TEST_DIR}${/}..
${EMPTY_ENV_FILE}   ${TEST_DIR}${/}fixtures${/}empty.env

*** Keywords ***
Run Compose
    [Arguments]    ${project}    ${overlay}    @{arguments}
    ${result}=    Run Process    docker    compose
    ...    --project-directory    ${ROOT}
    ...    --env-file    ${EMPTY_ENV_FILE}
    ...    -f    ${ROOT}${/}compose.yml
    ...    -f    ${overlay}
    ...    -p    ${project}
    ...    @{arguments}
    RETURN    ${result}

Run Compose Base
    [Arguments]    ${project}    @{arguments}
    ${result}=    Run Process    docker    compose
    ...    --project-directory    ${ROOT}
    ...    --env-file    ${EMPTY_ENV_FILE}
    ...    -f    ${ROOT}${/}compose.yml
    ...    -p    ${project}
    ...    @{arguments}
    RETURN    ${result}

Check Process Succeeded
    [Arguments]    ${result}
    Should Be Equal As Integers    ${result.rc}    0
    ...    msg=stdout: ${result.stdout}\nstderr: ${result.stderr}
