*** Settings ***
Documentation     Contract suite: the checked-in compose.yml and Caddyfile are
...               the standard. Starts the stack unchanged (only project,
...               ports and network names isolated) and verifies the real
...               Caddyfile validates and serves.
Library           Process
Library           OperatingSystem
Library           String
Resource          ../resources/stack.resource
Suite Setup       Start Test Stack
Suite Teardown    Stop Test Stack

*** Variables ***
${PROJECT}          caddy-robot-contract
${HTTP_PORT}        18081
${HTTPS_PORT}       18444
${BASE_HOST}        ${PROJECT}.localhost
${EXPECTED_BODY}    Caddy is up. Edit Caddyfile to serve your site.
${SUITE_DIR}        ${CURDIR}
${TEST_DIR}         ${SUITE_DIR}${/}..
${ROOT}             ${TEST_DIR}${/}..

*** Test Cases ***
Checked-in Caddyfile Validates
    [Documentation]    The container validates the checked-in Caddyfile.
    ${container}=    Get Caddy Container
    ${result}=    Run Process    docker    exec    ${container}
    ...    /bin/caddy    validate    --config    /etc/caddy/Caddyfile
    Check Process Succeeded    ${result}
    Should Contain    ${result.stdout}    Valid configuration

Base Site Serves Over HTTPS
    [Documentation]    The checked-in default site answers with its body.
    ${body}=    Get Base Body
    Should Be Equal    ${body}    ${EXPECTED_BODY}

Certificate Is Issued By The Local CA
    [Documentation]    The base site uses the internal CA for its hostname.
    ${command}=    Set Variable
    ...    echo | openssl s_client -connect 127.0.0.1:${HTTPS_PORT} -servername ${BASE_HOST} 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName
    ${result}=    Run Process    bash    -c    ${command}
    Check Process Succeeded    ${result}
    Should Contain    ${result.stdout}    Caddy Local Authority
    Should Contain    ${result.stdout}    DNS:${BASE_HOST}

Checked-in Caddyfile Is Mounted
    [Documentation]    Guards the contract: tests must not use a fixture here.
    ${container}=    Get Caddy Container
    ${format}=    Set Variable    {{range .Mounts}}{{if eq .Destination "/etc/caddy/Caddyfile"}}{{.Source}}{{end}}{{end}}
    ${result}=    Run Process    docker    inspect    --format    ${format}    ${container}
    Check Process Succeeded    ${result}
    ${source}=    Strip String    ${result.stdout}
    ${expected}=    Normalize Path    ${ROOT}${/}Caddyfile
    Should Be Equal    ${source}    ${expected}

*** Keywords ***
Start Test Stack
    Set Environment Variable    COMPOSE_PROJECT_NAME    ${PROJECT}
    Set Environment Variable    CADDY_BIND_ADDR    127.0.0.1
    Set Environment Variable    CADDY_HTTP_PORT    ${HTTP_PORT}
    Set Environment Variable    CADDY_HTTPS_PORT    ${HTTPS_PORT}
    Set Environment Variable    CADDY_DOMAIN    ${BASE_HOST}
    Set Environment Variable    ACME_EMAIL    ${EMPTY}
    Set Environment Variable    TZ    UTC
    Set Environment Variable    WEB_PROXY_NETWORK    ${PROJECT}-web-proxy
    Stop Test Stack
    ${result}=    Run Compose Base    ${PROJECT}    up    -d
    Check Process Succeeded    ${result}
    Wait Until Keyword Succeeds    90s    2s    Get Base Body

Stop Test Stack
    ${result}=    Run Compose Base    ${PROJECT}    down    -v    --remove-orphans
    Log    ${result.stdout}
    Log    ${result.stderr}

Get Caddy Container
    ${ids}=    Run Compose Base    ${PROJECT}    ps    -q    caddy
    Check Process Succeeded    ${ids}
    ${container}=    Strip String    ${ids.stdout}
    Should Not Be Empty    ${container}
    RETURN    ${container}

Get Base Body
    ${result}=    Run Process    curl    -fsSk    --resolve
    ...    ${BASE_HOST}:${HTTPS_PORT}:127.0.0.1
    ...    https://${BASE_HOST}:${HTTPS_PORT}/
    Check Process Succeeded    ${result}
    ${body}=    Strip String    ${result.stdout}
    RETURN    ${body}
