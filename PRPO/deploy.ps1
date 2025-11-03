# ================================================================
# PRISMA PRPO Deployment Script
# ================================================================
# Description: PowerShell script for deploying PRISMA PRPO application to IIS
# Author: DevOps Team
# Version: 1.0
# ================================================================

param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("Development", "Staging", "Production")]
    [string]$Environment = "Development",
    
    [Parameter(Mandatory=$false)]
    [string]$BuildConfiguration = "Release",
    
    [Parameter(Mandatory=$false)]
    [switch]$SkipBackup,
    
    [Parameter(Mandatory=$false)]
    [switch]$SkipTests,
    
    [Parameter(Mandatory=$false)]
    [string]$DeployPath = "C:\inetpub\wwwroot\PRISMA-PRPO",
    
    [Parameter(Mandatory=$false)]
    [string]$BackupPath = "C:\Backup\PRISMA-PRPO",
    
    [Parameter(Mandatory=$false)]
    [string]$SiteName = "PRISMA-PRPO",
    
    [Parameter(Mandatory=$false)]
    [string]$AppPoolName = "PRISMA-PRPO-Pool"
)

# ================================================================
# CONFIGURATION
# ================================================================
$ErrorActionPreference = "Stop"
$ProjectName = "PRPO"
$SolutionFile = "PRPO.sln"
$ProjectFile = "PRPO.csproj"
$PublishDir = "publish"
$LogFile = "deployment-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"

# ================================================================
# LOGGING FUNCTIONS
# ================================================================
function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logMessage = "[$timestamp] [$Level] $Message"
    Write-Host $logMessage
    Add-Content -Path $LogFile -Value $logMessage
}

function Write-Success {
    param([string]$Message)
    Write-Log $Message "SUCCESS"
}

function Write-Error-Log {
    param([string]$Message)
    Write-Log $Message "ERROR"
}

function Write-Warning-Log {
    param([string]$Message)
    Write-Log $Message "WARNING"
}

# ================================================================
# UTILITY FUNCTIONS
# ================================================================
function Test-Administrator {
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentUser)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-DotNetInstalled {
    try {
        $version = dotnet --version
        Write-Log "Found .NET version: $version"
        return $true
    }
    catch {
        Write-Error-Log ".NET SDK not found. Please install .NET 8.0 SDK."
        return $false
    }
}

function Test-IISInstalled {
    try {
        Import-Module WebAdministration -ErrorAction Stop
        Write-Log "IIS module loaded successfully"
        return $true
    }
    catch {
        Write-Error-Log "IIS not installed or WebAdministration module not available"
        return $false
    }
}

# ================================================================
# DEPLOYMENT FUNCTIONS
# ================================================================
function Stop-Application {
    Write-Log "Stopping application pool: $AppPoolName"
    try {
        if (Get-WebAppPool -Name $AppPoolName -ErrorAction SilentlyContinue) {
            Stop-WebAppPool -Name $AppPoolName
            Write-Success "Application pool stopped successfully"
            
            # Wait for the app pool to fully stop
            $timeout = 30
            $elapsed = 0
            while ((Get-WebAppPoolState -Name $AppPoolName).Value -ne "Stopped" -and $elapsed -lt $timeout) {
                Start-Sleep -Seconds 2
                $elapsed += 2
                Write-Log "Waiting for application pool to stop... ($elapsed/$timeout seconds)"
            }
        } else {
            Write-Warning-Log "Application pool '$AppPoolName' not found"
        }
    }
    catch {
        Write-Error-Log "Failed to stop application pool: $($_.Exception.Message)"
        throw
    }
}

function Start-Application {
    Write-Log "Starting application pool: $AppPoolName"
    try {
        if (Get-WebAppPool -Name $AppPoolName -ErrorAction SilentlyContinue) {
            Start-WebAppPool -Name $AppPoolName
            Write-Success "Application pool started successfully"
            
            # Wait for the app pool to be ready
            Start-Sleep -Seconds 10
        } else {
            Write-Warning-Log "Application pool '$AppPoolName' not found"
        }
    }
    catch {
        Write-Error-Log "Failed to start application pool: $($_.Exception.Message)"
        throw
    }
}

function Create-Backup {
    if ($SkipBackup) {
        Write-Log "Skipping backup as requested"
        return
    }
    
    Write-Log "Creating backup of current deployment"
    try {
        if (Test-Path $DeployPath) {
            $backupFolder = Join-Path $BackupPath (Get-Date -Format 'yyyyMMdd-HHmmss')
            New-Item -ItemType Directory -Path $backupFolder -Force | Out-Null
            
            Copy-Item -Path "$DeployPath\*" -Destination $backupFolder -Recurse -Force
            Write-Success "Backup created at: $backupFolder"
            
            # Clean old backups (keep last 5)
            $oldBackups = Get-ChildItem -Path $BackupPath -Directory | Sort-Object CreationTime -Descending | Select-Object -Skip 5
            foreach ($backup in $oldBackups) {
                Remove-Item -Path $backup.FullName -Recurse -Force
                Write-Log "Removed old backup: $($backup.Name)"
            }
        } else {
            Write-Warning-Log "No existing deployment found to backup"
        }
    }
    catch {
        Write-Error-Log "Failed to create backup: $($_.Exception.Message)"
        throw
    }
}

function Build-Application {
    Write-Log "Building application in $BuildConfiguration mode"
    try {
        # Restore NuGet packages
        Write-Log "Restoring NuGet packages..."
        dotnet restore $SolutionFile
        if ($LASTEXITCODE -ne 0) { throw "NuGet restore failed" }
        
        # Build solution
        Write-Log "Building solution..."
        dotnet build $SolutionFile --configuration $BuildConfiguration --no-restore
        if ($LASTEXITCODE -ne 0) { throw "Build failed" }
        
        Write-Success "Application built successfully"
    }
    catch {
        Write-Error-Log "Failed to build application: $($_.Exception.Message)"
        throw
    }
}

function Run-Tests {
    if ($SkipTests) {
        Write-Log "Skipping tests as requested"
        return
    }
    
    Write-Log "Running unit tests"
    try {
        dotnet test $SolutionFile --configuration $BuildConfiguration --no-build --verbosity normal
        if ($LASTEXITCODE -ne 0) { throw "Tests failed" }
        
        Write-Success "All tests passed"
    }
    catch {
        Write-Error-Log "Tests failed: $($_.Exception.Message)"
        throw
    }
}

function Publish-Application {
    Write-Log "Publishing application"
    try {
        # Clean publish directory
        if (Test-Path $PublishDir) {
            Remove-Item -Path $PublishDir -Recurse -Force
        }
        
        # Publish application
        dotnet publish $ProjectFile --configuration $BuildConfiguration --output $PublishDir --no-build
        if ($LASTEXITCODE -ne 0) { throw "Publish failed" }
        
        Write-Success "Application published successfully"
    }
    catch {
        Write-Error-Log "Failed to publish application: $($_.Exception.Message)"
        throw
    }
}

function Deploy-Files {
    Write-Log "Deploying files to $DeployPath"
    try {
        # Create deployment directory if it doesn't exist
        if (!(Test-Path $DeployPath)) {
            New-Item -ItemType Directory -Path $DeployPath -Force | Out-Null
            Write-Log "Created deployment directory: $DeployPath"
        }
        
        # Copy published files
        Copy-Item -Path "$PublishDir\*" -Destination $DeployPath -Recurse -Force
        
        # Update configuration for environment
        $envConfigFile = Join-Path $DeployPath "appsettings.$Environment.json"
        $mainConfigFile = Join-Path $DeployPath "appsettings.json"
        
        if (Test-Path $envConfigFile) {
            Copy-Item -Path $envConfigFile -Destination $mainConfigFile -Force
            Write-Log "Configuration updated for $Environment environment"
        }
        
        # Set proper permissions
        $acl = Get-Acl $DeployPath
        $accessRule = New-Object System.Security.AccessControl.FileSystemAccessRule("IIS_IUSRS", "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow")
        $acl.SetAccessRule($accessRule)
        Set-Acl -Path $DeployPath -AclObject $acl
        
        Write-Success "Files deployed successfully"
    }
    catch {
        Write-Error-Log "Failed to deploy files: $($_.Exception.Message)"
        throw
    }
}

function Test-Deployment {
    Write-Log "Performing health check"
    try {
        $healthUrl = "http://localhost/$SiteName/Home"
        $maxAttempts = 5
        $attempt = 1
        
        while ($attempt -le $maxAttempts) {
            try {
                Write-Log "Health check attempt $attempt/$maxAttempts"
                $response = Invoke-WebRequest -Uri $healthUrl -TimeoutSec 30 -UseBasicParsing
                
                if ($response.StatusCode -eq 200) {
                    Write-Success "Health check passed - Application is running"
                    return
                } else {
                    throw "Unexpected status code: $($response.StatusCode)"
                }
            }
            catch {
                if ($attempt -eq $maxAttempts) {
                    throw "Health check failed after $maxAttempts attempts: $($_.Exception.Message)"
                }
                Write-Warning-Log "Health check attempt $attempt failed, retrying in 10 seconds..."
                Start-Sleep -Seconds 10
                $attempt++
            }
        }
    }
    catch {
        Write-Error-Log "Health check failed: $($_.Exception.Message)"
        throw
    }
}

# ================================================================
# MAIN DEPLOYMENT PROCESS
# ================================================================
function Start-Deployment {
    $startTime = Get-Date
    Write-Log "=" * 60
    Write-Log "PRISMA PRPO Deployment Started"
    Write-Log "Environment: $Environment"
    Write-Log "Configuration: $BuildConfiguration"
    Write-Log "Deploy Path: $DeployPath"
    Write-Log "=" * 60
    
    try {
        # Pre-deployment checks
        Write-Log "Performing pre-deployment checks..."
        
        if (!(Test-Administrator)) {
            throw "This script must be run as Administrator"
        }
        
        if (!(Test-DotNetInstalled)) {
            throw ".NET SDK is required for deployment"
        }
        
        if (!(Test-IISInstalled)) {
            throw "IIS and WebAdministration module are required"
        }
        
        if (!(Test-Path $SolutionFile)) {
            throw "Solution file '$SolutionFile' not found. Please run this script from the project root directory."
        }
        
        Write-Success "Pre-deployment checks passed"
        
        # Deployment steps
        Build-Application
        Run-Tests
        Publish-Application
        Create-Backup
        Stop-Application
        Deploy-Files
        Start-Application
        Test-Deployment
        
        $endTime = Get-Date
        $duration = $endTime - $startTime
        
        Write-Log "=" * 60
        Write-Success "DEPLOYMENT COMPLETED SUCCESSFULLY!"
        Write-Log "Duration: $($duration.ToString('hh\:mm\:ss'))"
        Write-Log "Log file: $LogFile"
        Write-Log "=" * 60
        
    }
    catch {
        $endTime = Get-Date
        $duration = $endTime - $startTime
        
        Write-Log "=" * 60
        Write-Error-Log "DEPLOYMENT FAILED!"
        Write-Error-Log "Error: $($_.Exception.Message)"
        Write-Log "Duration: $($duration.ToString('hh\:mm\:ss'))"
        Write-Log "Log file: $LogFile"
        Write-Log "=" * 60
        
        # Try to restart the application if it was stopped
        try {
            Start-Application
        }
        catch {
            Write-Error-Log "Failed to restart application after deployment failure"
        }
        
        exit 1
    }
}

# ================================================================
# SCRIPT EXECUTION
# ================================================================
Start-Deployment