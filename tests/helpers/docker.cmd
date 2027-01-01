@echo off
setlocal EnableExtensions
if defined FAKE_DOCKER_LOG echo %*>>"%FAKE_DOCKER_LOG%"

if "%1"=="--version" (
  echo Docker version 27.0.0, build fake
  exit /b 0
)

if "%1"=="info" (
  if "%FAKE_DOCKER_DOWN%"=="1" (
    echo Cannot connect to the Docker daemon 1>&2
    exit /b 1
  )
  exit /b 0
)

if "%1"=="compose" (
  if "%2"=="version" (
    if defined FAKE_COMPOSE_VERSION (
      echo Docker Compose version v%FAKE_COMPOSE_VERSION%
    ) else (
      echo Docker Compose version v2.29.7
    )
    exit /b 0
  )
  if "%2"=="up" (
    if "%FAKE_DOCKER_UP_FAIL%"=="1" (
      echo simulated compose up failure 1>&2
      exit /b 1
    )
    exit /b 0
  )
  if "%2"=="down" (
    if "%FAKE_DOCKER_DOWN_FAIL%"=="1" (
      echo simulated compose down failure 1>&2
      exit /b 1
    )
    exit /b 0
  )
  exit /b 0
)

if "%1"=="volume" (
  if "%2"=="inspect" (
    if "%FAKE_DOCKER_VOLUME_EXISTS%"=="1" (
      echo [{}]
      exit /b 0
    )
    echo Error: No such volume: immich_postgres 1>&2
    exit /b 1
  )
  exit /b 0
)

exit /b 0
