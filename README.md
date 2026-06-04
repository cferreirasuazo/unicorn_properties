# List all workspaces (\* marks current)

terraform workspace list

# Create a new workspace

terraform workspace new dev

# Switch to an existing workspace

terraform workspace select prod

# Show current workspace

terraform workspace show

# Delete a workspace (must not be current)

terraform workspace delete dev
