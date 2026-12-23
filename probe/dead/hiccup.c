// hiccup <milliseconds> <pid>...: holds the processes for that time, as an overloaded machine does. For a test machine only.
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int count, char **values) {
    if (count < 3) return 2;
    int bad = 0;
    for (int i = 2; i < count; i++) bad |= kill(atoi(values[i]), SIGSTOP);
    usleep(atoi(values[1]) * 1000);
    for (int i = 2; i < count; i++) bad |= kill(atoi(values[i]), SIGCONT);
    if (bad) perror("hiccup");
    return bad != 0;
}
