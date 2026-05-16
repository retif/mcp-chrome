import { execSync } from 'child_process';
import fs from 'fs';
import path from 'path';

const distDir = path.join(__dirname, '..', '..', 'dist');
// Clean up the previous build
console.log('Cleaning up the previous build...');
try {
  fs.rmSync(distDir, { recursive: true, force: true });
} catch (err) {
  // Ignore the error if the directory does not exist
  console.log(err);
}

// Create the dist directory
fs.mkdirSync(distDir, { recursive: true });
fs.mkdirSync(path.join(distDir, 'logs'), { recursive: true }); // Create the logs directory
console.log('dist and dist/logs directories created/confirmed to exist');

// Compile TypeScript
console.log('Compiling TypeScript...');
execSync('tsc', { stdio: 'inherit' });

// Copy configuration files
console.log('Copying configuration files...');
const configSourcePath = path.join(__dirname, '..', 'mcp', 'stdio-config.json');
const configDestPath = path.join(distDir, 'mcp', 'stdio-config.json');

try {
  // Ensure the target directory exists
  fs.mkdirSync(path.dirname(configDestPath), { recursive: true });

  if (fs.existsSync(configSourcePath)) {
    fs.copyFileSync(configSourcePath, configDestPath);
    console.log(`Copied stdio-config.json to ${configDestPath}`);
  } else {
    console.error(`Error: configuration file not found: ${configSourcePath}`);
  }
} catch (error) {
  console.error('Error while copying configuration files:', error);
}

// Copy package.json and update its contents
console.log('Preparing package.json...');
const packageJson = require('../../package.json');

// Create installation instructions
const readmeContent = `# ${packageJson.name}

This program is the Native Messaging host for the Chrome extension.

## Installation Instructions

1. Make sure Node.js is installed
2. Install this program globally:
   \`\`\`
   npm install -g ${packageJson.name}
   \`\`\`
3. Register the Native Messaging host:
   \`\`\`
   # User-level installation (recommended)
   ${packageJson.name} register

   # If the user-level installation fails, you can try a system-level installation
   ${packageJson.name} register --system
   # Or use administrator privileges
   sudo ${packageJson.name} register
   \`\`\`

## Usage

This application is launched automatically by the Chrome extension; no manual execution is required.
`;

fs.writeFileSync(path.join(distDir, 'README.md'), readmeContent);

console.log('Copying wrapper scripts...');
const scriptsSourceDir = path.join(__dirname, '.');
const macOsWrapperSourcePath = path.join(scriptsSourceDir, 'run_host.sh');
const windowsWrapperSourcePath = path.join(scriptsSourceDir, 'run_host.bat');

const macOsWrapperDestPath = path.join(distDir, 'run_host.sh');
const windowsWrapperDestPath = path.join(distDir, 'run_host.bat');

try {
  if (fs.existsSync(macOsWrapperSourcePath)) {
    fs.copyFileSync(macOsWrapperSourcePath, macOsWrapperDestPath);
    console.log(`Copied ${macOsWrapperSourcePath} to ${macOsWrapperDestPath}`);
  } else {
    console.error(`Error: macOS wrapper script source file not found: ${macOsWrapperSourcePath}`);
  }

  if (fs.existsSync(windowsWrapperSourcePath)) {
    fs.copyFileSync(windowsWrapperSourcePath, windowsWrapperDestPath);
    console.log(`Copied ${windowsWrapperSourcePath} to ${windowsWrapperDestPath}`);
  } else {
    console.error(
      `Error: Windows wrapper script source file not found: ${windowsWrapperSourcePath}`,
    );
  }
} catch (error) {
  console.error('Error while copying wrapper scripts:', error);
}

// Add executable permissions to key JavaScript files and the macOS wrapper script
console.log('Adding executable permissions...');
const filesToMakeExecutable = ['index.js', 'cli.js', 'run_host.sh']; // cli.js is assumed to be in the dist root

filesToMakeExecutable.forEach((file) => {
  const filePath = path.join(distDir, file); // filePath is now the destination path
  try {
    if (fs.existsSync(filePath)) {
      fs.chmodSync(filePath, '755');
      console.log(`Added executable permission (755) to ${file}`);
    } else {
      console.warn(`Warning: ${filePath} does not exist, cannot add executable permission`);
    }
  } catch (error) {
    console.error(`Error while adding executable permission to ${file}:`, error);
  }
});

// Write node_path.txt immediately after build to ensure Chrome uses the correct Node.js version.
// This is critical for development mode where dist is deleted on each rebuild.
// The file points to the same Node.js that compiled the native modules (better-sqlite3 etc.)
console.log('Writing node_path.txt...');
const nodePathFile = path.join(distDir, 'node_path.txt');
fs.writeFileSync(nodePathFile, process.execPath, 'utf8');
console.log(`Wrote Node.js path: ${process.execPath}`);

console.log('✅ Build complete');
