*** Settings ***
Documentation     Caddy edge on the default bridge network. A downstream
...               http-echo container registers itself through container labels;
...               the site, redirect and internal certificate are derived from
...               those labels.
Library           Process
Library           OperatingSystem
Library           String
Resource          ../resources/stack.resource
Suite Setup       Start Test Stack
Suite Teardown    Stop Test Stack

*** Variables ***
${PROJECT}          caddy-robot-default
${HTTP_PORT}        18080
${HTTPS_PORT}       18443
${BACKEND_HOST}     app.localhost
${EXPECTED_BODY}    hello from downstream
${SUITE_DIR}        ${CURDIR}
${TEST_DIR}         ${SUITE_DIR}${/}..
${ROOT}             ${TEST_DIR}${/}..
${OVERLAY}          ${TEST_DIR}${/}fixtures${/}default_network.yml

*** Test Cases ***
HTTP Redirects To HTTPS
    [Documentation]    The HTTP listener answers the labelled host with 308.
    ${result}=    Run Process    curl    -sS    -o    /dev/null    -D    -
    ...    -H    Host: ${BACKEND_HOST}    http://127.0.0.1:${HTTP_PORT}/
    Check Process Succeeded    ${result}
    Should Contain    ${result.stdout}    308
    Should Contain    ${result.stdout}    Location: https://${BACKEND_HOST}/

HTTPS Serves The Downstream Body
    [Documentation]    The label-generated site proxies to the backend body.
    ${body}=    Get Backend Body
    Should Be Equal    ${body}    ${EXPECTED_BODY}

Certificate Is Issued By The Local CA
    [Documentation]    The leaf certificate is internal and names the label host.
    ${command}=    Set Variable
    ...    echo | openssl s_client -connect 127.0.0.1:${HTTPS_PORT} -servername ${BACKEND_HOST} 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName
    ${result}=    Run Process    bash    -c    ${command}
    Check Process Succeeded    ${result}
    Should Contain    ${result.stdout}    Caddy Local Authority
    Should Contain    ${result.stdout}    DNS:${BACKEND_HOST}

Caddy Uses Only Isolated Networks
    [Documentation]    Both attached networks are test-scoped; live web-proxy
    ...    is untouched.
    ${ids}=    Run Compose    ${PROJECT}    ${OVERLAY}    ps    -q    caddy
    Check Process Succeeded    ${ids}
    ${container}=    Strip String    ${ids.stdout}
    Should Not Be Empty    ${container}
    ${format}=    Set Variable    {{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}
    ${result}=    Run Process    docker    inspect    --format    ${format}    ${container}
    Check Process Succeeded    ${result}
    ${networks}=    Strip String    ${result.stdout}
    ${nets}=    Split String    ${networks}
    Length Should Be    ${nets}    2
    Should Contain    ${nets}    ${PROJECT}_default
    Should Contain    ${nets}    ${PROJECT}-web-proxy
    Should Not Contain    ${nets}    web-proxy

*** Keywords ***
Start Test Stack
    Set Environment Variable    COMPOSE_PROJECT_NAME    ${PROJECT}
    Set Environment Variable    CADDY_BIND_ADDR    127.0.0.1
    Set Environment Variable    CADDY_HTTP_PORT    ${HTTP_PORT}
    Set Environment Variable    CADDY_HTTPS_PORT    ${HTTPS_PORT}
    Set Environment Variable    CADDY_DOMAIN    ${PROJECT}.localhost
    Set Environment Variable    ACME_EMAIL    ${EMPTY}
    Set Environment Variable    TZ    UTC
    Set Environment Variable    TEST_FIXTURES    ${TEST_DIR}${/}fixtures
    Set Environment Variable    WEB_PROXY_NETWORK    ${PROJECT}-web-proxy
    Stop Test Stack
    ${result}=    Run Compose    ${PROJECT}    ${OVERLAY}    up    -d
    Check Process Succeeded    ${result}
    Wait Until Keyword Succeeds    90s    2s    Get Backend Body

Stop Test Stack
    ${result}=    Run Compose    ${PROJECT}    ${OVERLAY}    down    -v    --remove-orphans
    Log    ${result.stdout}
    Log    ${result.stderr}

Get Backend Body
    ${result}=    Run Process    curl    -fsSk    --resolve
    ...    ${BACKEND_HOST}:${HTTPS_PORT}:127.0.0.1
    ...    https://${BACKEND_HOST}:${HTTPS_PORT}/
    Check Process Succeeded    ${result}
    ${body}=    Strip String    ${result.stdout}
    RETURN    ${body}
