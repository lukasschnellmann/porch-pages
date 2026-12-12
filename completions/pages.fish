complete -c pages -f
complete -c pages -n __fish_use_subcommand -a deploy -d "Upload a folder or HTML file and go live"
complete -c pages -n __fish_use_subcommand -a preview -d "Upload to the secret preview"
complete -c pages -n __fish_use_subcommand -a release -d "Make the preview live"
complete -c pages -n __fish_use_subcommand -a "list ls" -d "List sites with their URLs"
complete -c pages -n __fish_use_subcommand -a rotate -d "New preview URL, the old one stops working"
complete -c pages -n __fish_use_subcommand -a "remove rm" -d "Delete a site and its preview"
complete -c pages -n __fish_use_subcommand -a requests -d "Show open access requests"
complete -c pages -n __fish_use_subcommand -a approve -d "Add a person to pages-users.nix"
complete -c pages -n __fish_use_subcommand -a reject -d "Delete an access request"
complete -c pages -n __fish_use_subcommand -a rekey -d "Replace a person's key"
complete -c pages -n __fish_use_subcommand -l version -d "Print the version"
complete -c pages -n "__fish_seen_subcommand_from deploy preview release rotate remove rm" -l internal -d "Internal site (LAN and tailnet)"
complete -c pages -n "__fish_seen_subcommand_from deploy preview rekey" -F
