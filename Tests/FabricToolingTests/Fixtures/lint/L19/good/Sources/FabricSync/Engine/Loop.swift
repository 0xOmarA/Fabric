/// A production loop is not L19's.
package func drain() async {
    while true {
        await Task.yield()
    }
}
