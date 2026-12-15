#include <cerrno>
#include <cstdlib>
#include <thread>
#include <unistd.h>

int llama_server(int argc, char **argv);

int main(int argc, char **argv) {
    // OpenHootCore owns the only writer. A crash or forced quit must also release the model's GPU memory.
    if (std::getenv("OPENHOOT_POLISH_PARENT_PIPE")) {
        std::thread([] {
            char byte;
            ssize_t count;
            do {
                count = read(STDIN_FILENO, &byte, 1);
            } while (count > 0 || (count < 0 && errno == EINTR));
            _exit(0);
        }).detach();
    }
    return llama_server(argc, argv);
}
