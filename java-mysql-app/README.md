#### This project is for the Devops bootcamp exercise for 
#### "Containers - Docker" 
### Rollback
Each release is a version tag (1.6, 1.7, …), never `latest`. The running version is set by one line in `.env`:
    APP_TAG=1.7
To roll back: set APP_TAG to the last good tag and run `docker compose up -d`.
Compose recreates only the app container; MySQL and its data volume are untouched.
Tested: bad release 1.8 → rolled back to 1.7 in <X> seconds.

