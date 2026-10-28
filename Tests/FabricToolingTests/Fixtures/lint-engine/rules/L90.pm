# Fixture rule of LintEngineTests: it wants no file at all although it guards Sources, the shape of a rule whose
# file selection broke, which the engine must report as an internal error instead of a clean run.
package Lint::Rule::L90;

use strict;
use warnings;

return {
    id => 'L90',
    bases => ['Sources'],
    wants => sub { return 0 },
    scan => sub { return ([]) },
};
