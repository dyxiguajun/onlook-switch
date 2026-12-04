    # BEGIN Onlook Switch private download
    location = /onlook-switch { return 308 /onlook-switch/; }
    location ^~ /onlook-switch/ {
        proxy_pass http://127.0.0.1:19974;
        proxy_set_header Host $host;
        proxy_set_header Cookie "";
        proxy_set_header Cf-Access-Jwt-Assertion "";
    }
    # END Onlook Switch private download
