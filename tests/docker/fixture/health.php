<?php
/**
 * The health check the Docker stack waits on before the tests are allowed to start.
 *
 * The fixture keeps its state in a file on a tmpfs of its own (docker-compose.yml). Answering OK only once that file
 * exists is what proves the state can be written: fixture_save() does not complain when it cannot.
 */

require __DIR__ . '/_fixture/fixture.php';

fixture_state();

header('Content-Type: text/plain');

if (!is_file(FIXTURE_STATE_FILE) || !is_writable(FIXTURE_STATE_FILE))
{
	http_response_code(500);

	echo 'The fixture cannot write its state to ' . FIXTURE_STATE_FILE;

	return;
}

echo 'OK';
