*** Settings ***
Documentation     Mechanism suite: caddy joins an external macvlan network and
...               receives an address from Docker IPAM. A client container on
...               that network reaches the label site on caddy's macvlan IP;
...               the backend stays on the stack's bridge network.
Library           Process
Library           OperatingSystem
Library           String
Resource          ../resources/stack.resource
Suite Setup       Start Test Stack
Suite Teardown    Stop Test Stack

*** Variables ***
${PROJECT}          caddy-robot-macvlan
${HTTP_PORT}        18082
${HTTPS_PORT}       18445
${BACKEND_HOST}     macvlan.localhost
${EXPECTED_BODY}    hello via macvlan
${NETWORK}          ${PROJECT}-macvlan
${SUBNET}           192.0.2.0/24
${GATEWAY}          192.0.2.1
${IP_RANGE}         192.0.2.16/28
${CLIENT_IMAGE}     curlimages/curl:8.23.0
${CLIENT_NAME}      ${PROJECT}-client
${SUITE_DIR}        ${CURDIR}
${TEST_DIR}         ${SUITE_DIR}${/}..
${OVERLAY}          ${TEST_DIR}${/}fixtures${/}macvlan.yml

*** Test Cases ***
Caddy Has A Macvlan Address
    [Documentation]    Docker IPAM assigns an address from the test network.
    ${ip}=    Get Caddy Macvlan IP
    Should Not Be Empty    ${ip}
    Should Start With    ${ip}    192.0.2.
    Should Not Be Equal    ${ip}    192.0.2.1

Label Site Serves Via The Macvlan Client
    [Documentation]    The client on the macvlan network reaches the label site.
    ${body}=    Get Macvlan Client Body
    Should Be Equal    ${body}    ${EXPECTED_BODY}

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
    Set Environment Variable    TEST_MACVLAN_NETWORK    ${NETWORK}
    ${parent}=    Get Macvlan Parent
    Stop Test Stack
    Skip If    '${parent}' \=\= ''    No default-route interface; macvlan not testable
    ${parent_opt}=    Set Variable    parent\=${parent}
    ${created}=    Run Process    docker    network    create    -d    macvlan
    ...    --subnet    ${SUBNET}    --gateway    ${GATEWAY}    --ip-range    ${IP_RANGE}
    ...    -o    ${parent_opt}    ${NETWORK}
    IF    ${created.rc} != 0
        Skip    macvlan network creation failed on ${parent}: ${created.stderr}
    END
    ${result}=    Run Compose    ${PROJECT}    ${OVERLAY}    up    -d
    Check Process Succeeded    ${result}
    Wait Until Keyword Succeeds    120s    2s    Get Macvlan Client Body

Stop Test Stack
    ${result}=    Run Compose    ${PROJECT}    ${OVERLAY}    down    -v    --remove-orphans
    Log    ${result.stdout}
    Log    ${result.stderr}
    Run Process    docker    rm    -f    ${CLIENT_NAME}
    Run Process    docker    network    rm    ${NETWORK}

Get Macvlan Parent
    ${configured}=    Get Environment Variable    MACVLAN_PARENT    ${EMPTY}
    IF    '${configured}' != ''
        RETURN    ${configured}
    END
    ${result}=    Run Process    bash    -c    ip route show default | awk '/^default/ {print $5; exit}'
    ${parent}=    Strip String    ${result.stdout}
    RETURN    ${parent}

Get Caddy Container
    ${ids}=    Run Compose    ${PROJECT}    ${OVERLAY}    ps    -q    caddy
    Check Process Succeeded    ${ids}
    ${container}=    Strip String    ${ids.stdout}
    Should Not Be Empty    ${container}
    RETURN    ${container}

Get Caddy Macvlan IP
    ${container}=    Get Caddy Container
    ${format}=    Set Variable    {{(index .NetworkSettings.Networks "${NETWORK}").IPAddress}}
    ${result}=    Run Process    docker    inspect    --format    ${format}    ${container}
    Check Process Succeeded    ${result}
    ${ip}=    Strip String    ${result.stdout}
    Should Not Be Empty    ${ip}
    RETURN    ${ip}

Get Macvlan Client Body
    ${ip}=    Get Caddy Macvlan IP
    ${result}=    Run Process    docker    run    --rm    --name    ${CLIENT_NAME}
    ...    --network    ${NETWORK}    ${CLIENT_IMAGE}
    ...    -fsSk    --resolve    ${BACKEND_HOST}:443:${ip}
    ...    https://${BACKEND_HOST}/
    Check Process Succeeded    ${result}
    ${body}=    Strip String    ${result.stdout}
    RETURN    ${body}
