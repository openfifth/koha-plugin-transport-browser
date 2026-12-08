# Koha Plugin: Transport Browser

A Koha plugin tool that provides a simple FTP/SFTP directory browser using the Koha::File::Transport infrastructure.

## Features

- Browse configured FTP and SFTP transport servers
- Navigate remote directory structures
- View file listings with details (name, size, modification time, permissions)
- Works with Koha's built-in transport server configuration
- Optionally download, upload, rename and delete files, per transport, for named users (view-only until configured)

## Requirements

- Koha 25.11 or later (requires Koha::File::Transport infrastructure)
- Configured transport servers (Administration > SFTP Servers)

## Installation

1. Download the latest `.kpz` file from the releases
2. Go to Koha Staff Interface > Administration > Plugins
3. Click "Upload plugin"
4. Select the downloaded `.kpz` file
5. Enable the plugin

## Usage

### Accessing the Transport Browser

1. Log in to the Koha Staff Interface
2. Navigate to **Tools > Plugins**
3. Find "Transport Browser" in the plugins list
4. Click "Run" or access directly via the plugin's tool link

### Configuring Transport Servers

Before using the Transport Browser, ensure transport servers are configured:

1. Go to **Administration > SFTP Servers**
2. Click "Add a new SFTP server" or "New FTP server"
3. Fill in the connection details:
   - **Server name**: A descriptive name for the server
   - **Host**: The server hostname or IP address
   - **Port**: Connection port (default 22 for SFTP, 21 for FTP)
   - **Username**: Login username
   - **Password**: Login password (stored securely)
   - **Download directory**: Optional default download path
4. Test the connection to ensure it works
5. Save the configuration

### Permissions and Configuration

The whole tool requires the `manage_file_transports` permission. Staff without
it see an access-denied page. Saving settings on the Configure page also
requires `manage_file_transports`.

Everything is view-only until configured. To enable file operations:

1. Go to **Tools > Plugins**, then **Actions > Configure** for Transport Browser
2. For each transport, tick the operations to enable: download, upload,
   rename, delete
3. List the login names (userids) of the staff who may change files
4. Save

An operation is available only when the transport has it enabled **and** the
user is listed. There is no superlibrarian exemption. By default no operation
is enabled on any transport and no user is listed.

### File Operations

Enabled operations appear in the file listing (upload above the table, the
others on each file row):

- **Download**: fetches the file through the server and sends it to your browser
- **Upload**: sends a chosen file to the current directory. The name is the
  uploaded file's own name. Uploads never overwrite an existing file or
  directory (name clashes are case-insensitive), are limited to 50 MB, and
  empty files are refused
- **Rename**: renames a file in the same directory; it will not replace an
  existing name
- **Delete**: removes a file after a confirmation page

Rules: operations apply to files only, never directories; names may not
contain `/` or any control character (including CR, LF, TAB and DEL), or be
empty, `.` or `..`. Renaming a file to its current name is refused.

Limits: the no-overwrite check is a list-then-write check, not atomic, so a
file created by someone else in the instant between the two can still be
replaced. The 50 MB upload cap is applied after the web server has received
the body; set a request body limit at the proxy if you need to stop oversized
uploads earlier.

Every attempt, including refused ones, is recorded in the Koha action log
under module `TRANSPORT_BROWSER` (actions `DOWNLOAD`, `UPLOAD`, `RENAME`,
`DELETE`; the object is the transport id and the info holds the user, path,
file name and outcome). The `attempted` entry is written before the transfer
starts: if it cannot be written the operation is refused (fail closed). A
second, best-effort entry records the result (`success` or `failure`, with the
error text); refused requests are recorded as `denied` or `rejected` (with the
reason).

### Basic Directory Browsing

1. **Select a Transport Server**
   - From the Transport Browser main page, you'll see cards for each configured server
   - Each card shows server type (SFTP/FTP), host, port, and username
   - Click "Browse" on the desired server card

2. **Navigate Directories**
   - The current path is displayed at the top
   - Click on folder names to enter subdirectories
   - Use "Parent Directory" button to go up one level
   - Use "Root" button to return to the server's root directory

3. **View File Information**
   - Files and folders are listed in a table with columns:
     - **Name**: File/folder name (folders are shown in bold)
     - **Size**: File size in bytes (folders show "—" )
     - **Modified**: Last modification date and time
     - **Permissions**: Unix-style permissions (e.g., `-rw-r--r--` or `drwxr-xr-x`)

### Common Workflows for Librarians

#### Checking Available Files for Import

- Use the Transport Browser to verify MARC files or other resources are available on vendor servers
- Note file sizes and modification dates to track updates
- Check permissions to ensure files are readable

#### Verifying Server Connectivity

- Attempt to browse a server to confirm it's accessible
- If connection fails, check server configuration or contact system administrator
- Use for routine monitoring of data supplier connections

#### Finding Specific Files

- Navigate through directory structures to locate specific files
- Use the table sorting (click column headers) to organize by name, size, or date
- Check modification times to identify recently updated files

#### Directory Structure Analysis

- Browse to understand how vendor organizes their file deliveries
- Identify recurring directories or naming patterns
- Plan automated import configurations based on observed structures

### Common Workflows for Administrators

#### Server Configuration Management

- Regularly review configured transport servers
- Update credentials as needed
- Add new vendor servers as library acquires new data sources

#### Troubleshooting Connection Issues

- Test connections through the Transport Browser interface
- Check server logs for connection attempts
- Verify firewall settings and network connectivity

#### File System Monitoring

- Monitor available disk space on remote servers (if accessible)
- Check for unusual file permissions or ownership
- Verify data integrity by checking file sizes against expectations

## Building from Source

```bash
# Install dependencies (if not already installed)
npm install

# Create a release package
npm run release
```

This will create a `koha-plugin-transport-browser-vX.Y.Z.kpz` file.

## Version Management

```bash
# Increment patch version (1.0.0 -> 1.0.1)
npm run version:patch

# Increment minor version (1.0.0 -> 1.1.0)
npm run version:minor

# Increment major version (1.0.0 -> 2.0.0)
npm run version:major
```

## License

This project is licensed under the GNU Affero General Public License v3.0 or later - see the [LICENSE](LICENSE) file for details.

## Author

Martin Renvoize
