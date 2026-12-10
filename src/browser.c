#include "browser.h"

#include <errno.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(__APPLE__)
#define OPEN_CMD "open"
#else
#define OPEN_CMD "xdg-open"
#endif

/* Spawn the opener directly instead of handing a shell a string built from the
 * URL. `url` reaches here from the OAuth authorize URL (which embeds the
 * instance and PKCE state), so shell interpolation would be a command
 * injection surface: no quoting scheme is needed when the URL is passed as an
 * argv element. */
bool open_browser(const char *url) {
  if (url == nullptr) return false;

  pid_t pid = fork();
  if (pid < 0) return false;
  if (pid == 0) {
    execlp(OPEN_CMD, OPEN_CMD, url, (char *)nullptr);
    _exit(127);
  }

  int status = 0;
  while (waitpid(pid, &status, 0) < 0) {
    if (errno != EINTR) return false;
  }
  return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}
