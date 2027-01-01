<?php
/**
 * @package    AkeebaJsonBackupAPI
 * @copyright  Copyright (c)2008-2027 Nicholas K. Dionysopoulos / Akeeba Ltd
 * @license    AGPL-3.0-or-later
 */

namespace Akeeba\BackupJsonApi\Tests\Unit\HttpAbstraction;

use Akeeba\BackupJsonApi\Exception\CommunicationError;
use Akeeba\BackupJsonApi\HttpAbstraction\HttpClientGuzzle;
use Akeeba\BackupJsonApi\Options;
use Akeeba\BackupJsonApi\Tests\Unit\UnitTestCase;
use GuzzleHttp\Client;
use GuzzleHttp\Exception\ConnectException;
use GuzzleHttp\Handler\MockHandler;
use GuzzleHttp\HandlerStack;
use GuzzleHttp\Psr7\Request;
use GuzzleHttp\Psr7\Response;
use PHPUnit\Framework\Attributes\CoversClass;

/**
 * How the Guzzle client treats error statuses and failed transfers.
 */
#[CoversClass(HttpClientGuzzle::class)]
class GuzzleClientTest extends UnitTestCase
{
	private const URL = 'https://www.example.com/index.php?_akeebaAuth=TheSecret&view=Api';

	private function client(Response|\Throwable $answer): HttpClientGuzzle
	{
		$options = $this->makeOptions(['apiVersion' => 2, 'verb' => 'GET', 'secret' => 'TheSecret']);

		return new class ($options, new MockHandler([$answer])) extends HttpClientGuzzle {
			public function __construct(Options $options, private MockHandler $handler)
			{
				parent::__construct($options);
			}

			protected function getClient(): Client
			{
				return new Client(['handler' => HandlerStack::create($this->handler)]);
			}
		};
	}

	public function testTheBodyOfAnErrorStatusIsStillRead(): void
	{
		$client = $this->client(new Response(500, [], '{"status":200,"data":"hello"}'));

		$this->assertSame('hello', $client->doQuery('getVersion')->body->data);
	}

	public function testAnErrorStatusFailsADownloadAndLeavesNothingBehind(): void
	{
		$fp = fopen('php://temp', 'w+');

		try
		{
			$this->client(new Response(404, [], 'No such part'))->downloadToFile(self::URL, $fp);
			$this->fail('The download should have failed');
		}
		catch (CommunicationError $e)
		{
			$this->assertStringContainsString('HTTP status 404', $e->getMessage());
			$this->assertStringNotContainsString('TheSecret', $e->getMessage());
		}

		$this->assertSame(0, fstat($fp)['size']);
	}

	public function testAFailedTransferDoesNotGiveAwayTheCredential(): void
	{
		$failure = new ConnectException('cURL error 7: Failed to connect for ' . self::URL, new Request('GET', self::URL));

		try
		{
			$this->client($failure)->doQuery('getVersion');
			$this->fail('The request should have failed');
		}
		catch (CommunicationError $e)
		{
			$this->assertStringContainsString('https://www.example.com/index.php', $e->getMessage());
			$this->assertStringNotContainsString('TheSecret', (string) $e);
		}
	}
}
